/* fic_io.h -- Ficus IO-a (docs/IO-DESIGN.md IO-D2, IO-D3, IO-D9, IO-D14): the C shims of the runtime owned modules `Cli` and
 * `Console` (overlay/Cli.fic, overlay/Console.fic). Each shim is the C side of an `extern task` (FFI-e1, docs/FFI-DESIGN.md FFI-D6):
 * synchronous, `int sym(args)`, 0 is success (the error types are Never, so a shim never fails). Emitted by the C generator only in a
 * program that reaches one of them (Ficus.Mono.Io), before the scheduler, whose text it patches (Ficus.Mono.Io.patchSched):
 *
 *   - stdout is the FILE that Debug.log uses, so their order is kept; stdio buffers it (line buffered on a terminal, fully otherwise).
 *     It is flushed before every wait of the loop (fic_sched.h), before every stderr write, by Console.flush, at Cli.exit and at the end.
 *     stderr is unbuffered (stdio's rule).
 *   - Cli.exit n: flush stdout and record n (its low 8 bits, as the OS keeps them); the scheduler stops running processes and timers
 *     (the patched loops test fic_io_code), the generated main tears the program down as at a natural end (so a counted build still
 *     ends with 0 live objects) and returns the code (fic_io_status).
 *   - SIGPIPE: a write to a closed stdout or stderr ends the program quietly with exit code 141 (fic_io_setup, called first by main).
 *     The handler only calls _exit (async-signal-safe); nothing is flushed or torn down.
 */
#ifndef FIC_IO_H
#define FIC_IO_H

#include <signal.h>
#include <unistd.h>

static int fic_io_code = -1;                     /* the code of Cli.exit; -1 while the program runs */

static void fic_io_sigpipe(int sig) { (void)sig; _exit(141); }

static FIC_UNUSED void fic_io_setup(void) { signal(SIGPIPE, fic_io_sigpipe); }

static FIC_UNUSED int fic_io_status(void) { return fic_io_code < 0 ? 0 : fic_io_code; }

/* Console.print: the bytes of the string, no newline (borrowed view, FFI-D3) */
int fic_io_print(const char *s, size_t n) {
  if (n != 0) fwrite(s, 1, n, stdout);
  return 0;
}

/* Console.eprint: stdout first, so the two streams interleave as written */
int fic_io_eprint(const char *s, size_t n) {
  fflush(stdout);
  if (n != 0) fwrite(s, 1, n, stderr);
  fflush(stderr);
  return 0;
}

int fic_io_flush(void) {
  fflush(stdout);
  return 0;
}

/* Cli.exit: the rest of the turn and the loop do not run (the patched scheduler); main returns the code after the teardown */
int fic_io_exit(int64_t code) {
  fflush(stdout);
  if (fic_io_code < 0) fic_io_code = (int)(code & 255);
  return 0;
}

#endif /* FIC_IO_H */
