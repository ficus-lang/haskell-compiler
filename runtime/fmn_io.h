/* fmn_io.h -- Firmiana IO-a (docs/IO-DESIGN.md IO-D2, IO-D3, IO-D9, IO-D14): the C shims of the runtime owned modules `Cli` and
 * `Console` (overlay/Cli.fmn, overlay/Console.fmn). Each shim is the C side of an `extern task` (FFI-e1, docs/FFI-DESIGN.md FFI-D6):
 * synchronous, `int sym(args)`, 0 is success (the error types are Never, so a shim never fails). Emitted by the C generator only in a
 * program that reaches one of them (Firmiana.Mono.Io), before the scheduler, whose text it patches (Firmiana.Mono.Io.patchSched):
 *
 *   - stdout is the FILE that Debug.log uses, so their order is kept; stdio buffers it (line buffered on a terminal, fully otherwise).
 *     It is flushed before every wait of the loop (fmn_sched.h), before every stderr write, by Console.flush, at Cli.exit and at the end.
 *     stderr is unbuffered (stdio's rule).
 *   - Cli.exit n: flush stdout and record n (its low 8 bits, as the OS keeps them); the scheduler stops running processes and timers
 *     (the patched loops test fmn_io_code), the generated main tears the program down as at a natural end (so a counted build still
 *     ends with 0 live objects) and returns the code (fmn_io_status).
 *   - SIGPIPE: a write to a closed stdout or stderr ends the program quietly with exit code 141 (fmn_io_setup, called first by main).
 *     The handler only calls _exit (async-signal-safe); nothing is flushed or torn down. Windows: the same code, fmn_win_out.h (WIN-C).
 */
#ifndef FMN_IO_H
#define FMN_IO_H

#if !defined(__wasi__) && !defined(_WIN32)
#include <signal.h>                              /* WASI has no signals (IO-b sync: W2 reactor, W0 command builds) */
#endif
#include <unistd.h>
#include <string.h>

#ifndef FMN_MT
static int fmn_io_code = -1;                     /* the code of Cli.exit; -1 while the program runs */
#else
static int fmn_io_code_at = -1;                  /* T1c-3 M2: set once, by the first thread that exits; every thread reads it */
#define fmn_io_code __atomic_load_n(&fmn_io_code_at, __ATOMIC_ACQUIRE)
#define fmn_io_reset() __atomic_store_n(&fmn_io_code_at, -1, __ATOMIC_RELEASE)   /* fmn_rx_reset (fmn_host_rx.c), one thread left */
static void fmn_mt_stop_request(void);           /* fmn_mt_stop.h */
#endif

#if !defined(__wasi__) && !defined(_WIN32)
static void fmn_io_sigpipe(int sig) { (void)sig; _exit(141); }

static FMN_UNUSED void fmn_io_setup(void) { signal(SIGPIPE, fmn_io_sigpipe); }
#else
static FMN_UNUSED void fmn_io_setup(void) { }      /* WASI: no SIGPIPE; Windows: fmn_win_out.h */
#endif

static FMN_UNUSED int fmn_io_status(void) { return fmn_io_code < 0 ? 0 : fmn_io_code; }

/* Console.print: the bytes of the string, no newline (borrowed view, FFI-D3) */
int fmn_io_print(const char *s, size_t n) {
  if (n != 0) fwrite(s, 1, n, stdout);
  return 0;
}

/* Console.eprint: stdout first, so the two streams interleave as written */
int fmn_io_eprint(const char *s, size_t n) {
  fflush(stdout);
  if (n != 0) fwrite(s, 1, n, stderr);
  fflush(stderr);
  return 0;
}

int fmn_io_flush(void) {
  fflush(stdout);
  return 0;
}

/* Cli.exit: the rest of the turn and the loop do not run (the patched scheduler); main returns the code after the teardown */
int fmn_io_exit(int64_t code) {
  fflush(stdout);
#ifndef FMN_MT
  if (fmn_io_code < 0) fmn_io_code = (int)(code & 255);
#else
  {
    int none = -1;
    if (__atomic_compare_exchange_n(&fmn_io_code_at, &none, (int)(code & 255), 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) fmn_mt_stop_request();
  }
#endif
  return 0;
}

/* ---- IO-b (IO-D4, IO-D6, IO-D12): the command line and the environment. main(argc, argv) records them (fmn_io_args) before
        fmn_main. A list of strings crosses the extern boundary as one String, each item followed by a NUL byte (an argument or an
        environment entry cannot hold one); fmn_ffi_string repairs invalid UTF-8 to U+FFFD (a bad sequence cannot span a NUL, so
        this is the repair of each item). The overlay (Cli.fmn) splits it. ---- */

static int fmn_io_argc;
static char **fmn_io_argv;
#ifndef _WIN32                                   /* Windows: <stdlib.h> declares it (a macro there) */
extern char **environ;
#endif

static FMN_UNUSED void fmn_io_args(int argc, char **argv) {
#ifdef _WIN32
  fmn_win_utf8_args(&argc, &argv);               /* WIN-1 (fmn_win.h) */
#endif
  fmn_io_argc = argc; fmn_io_argv = argv;
}

/* the items of a NULL terminated array of C strings, from index `from`, each followed by NUL, as one Firmiana String */
static fmn_ref fmn_io_join(char **items, int from) {
  size_t n = 0, k;
  int i;
  char *buf;
  fmn_ref r;
  for (i = from; items != NULL && items[i] != NULL; i++) n += strlen(items[i]) + 1;
  buf = (char *)malloc(n + 1);
  if (buf == NULL) { fputs("out of memory\n", stderr); exit(1); }
  for (i = from, n = 0; items != NULL && items[i] != NULL; i++) { k = strlen(items[i]); memcpy(buf + n, items[i], k); n += k; buf[n++] = 0; }
  r = fmn_ffi_string(buf, n);
  free(buf);
  return r;
}

/* Cli.arguments: argv[1..] */
int fmn_io_arguments(fmn_ref *ok) {
  *ok = fmn_io_join(fmn_io_argc > 1 ? fmn_io_argv : NULL, 1);
  return 0;
}

/* Cli.programName: argv[0] as given ("" when the system gives none) */
int fmn_io_program_name(fmn_ref *ok) {
  const char *s = fmn_io_argc > 0 && fmn_io_argv[0] != NULL ? fmn_io_argv[0] : "";
  *ok = fmn_ffi_string(s, strlen(s));
  return 0;
}

/* Cli.getEnv: the value, or a single NUL for an unset variable (a value cannot hold one); a name that is empty or holds `=` or NUL
   is unset, as on node */
int fmn_io_get_env(const char *name, size_t n, fmn_ref *ok) {
  char *key;
  const char *v = NULL;
  if (n != 0 && memchr(name, '=', n) == NULL && memchr(name, 0, n) == NULL) {
    key = (char *)malloc(n + 1);
    if (key == NULL) { fputs("out of memory\n", stderr); exit(1); }
    memcpy(key, name, n); key[n] = 0;
    v = getenv(key);
    free(key);
  }
  *ok = v != NULL ? fmn_ffi_string(v, strlen(v)) : fmn_ffi_string("", 1);
  return 0;
}

/* Cli.environment: every `name=value` entry */
int fmn_io_environment(fmn_ref *ok) {
  *ok = fmn_io_join(environ, 0);
  return 0;
}

/* Console.isTerminal: 0 stdin, 1 stdout, 2 stderr */
int fmn_io_is_terminal(int64_t fd, int *ok) {
  *ok = (fd >= 0 && fd <= 2) ? isatty((int)fd) != 0 : 0;
  return 0;
}

/* Clock.monotonic (fmn_io_monotonic) is after the scheduler: Firmiana.Mono.Io.patchSched appends it, it reads the loop's clock */

#endif /* FMN_IO_H */
