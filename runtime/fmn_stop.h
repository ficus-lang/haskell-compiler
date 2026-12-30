/* fmn_stop.h -- STOP-1 (docs/notes/STOP-1.md): the end of a program that has reached a limit (no memory, the budget of a regular expression, a full
 * table, the system gives no pipe, thread or event): a message on stderr and exit code 1, as Debug.todo. abort(), which leaves a core dump, is for
 * faults of the runtime and the compiler only (FMN_CHECK, FMN_DROP_ALL, "internal:", FMN_UNREACHABLE).
 *
 * The first text of the runtime that a function needs: in the C of a program it stands before fmn_rt.h, which includes it on its own only in the
 * runtime tests. `exit` is the library's, or that of fmn_mt_exit.h in a program with worker threads; in a page of WebAssembly it ends the
 * instance (FmnExit of the shim). No function here allocates. */
#ifndef FMN_STOP_H
#define FMN_STOP_H
#include <stdio.h>
#include <stdlib.h>

/* POST44-FIX: a crash of the program (Debug.todo, a forced lazy value, `==` on functions, a too deep Json value, a mailbox misuse) ends it with
   live objects by design. Under AddressSanitizer the leak check at the end (LeakSanitizer asks this function) is left out after such a crash;
   the crash text and the exit code are unchanged. Other builds: nothing. */
#if defined(__SANITIZE_ADDRESS__)
#  define FMN_ASAN_BUILD 1
#elif defined(__has_feature)
#  if __has_feature(address_sanitizer)
#    define FMN_ASAN_BUILD 1
#  endif
#endif
#ifdef FMN_ASAN_BUILD
static volatile int fmn_crashing;
int __lsan_is_turned_off(void);
int __lsan_is_turned_off(void) { return fmn_crashing; }
#  define FMN_CRASHING() (fmn_crashing = 1)
#else
#  define FMN_CRASHING() ((void)0)
#endif

/* the message is whole lines, with their newline: one write, so that the lines of two threads do not mix */
#if defined(__GNUC__) && !defined(__TINYC__)
static void fmn_stop(const char *message) __attribute__((noinline, cold, noreturn, unused));
static void fmn_oom(void) __attribute__((noinline, cold, noreturn, unused));
#endif
#ifdef FMN_MT_EXIT_H
static int fmn_stop_said;                                           /* atomic */
#endif
static void fmn_stop(const char *message) {
#ifdef FMN_MT_EXIT_H                                                 /* workers: when the memory is used up, several come here; one message is enough */
#ifndef __TINYC__          /* fmn_mt_base.h's replacements of the __atomic builtins for tcc come later in the text, and a tcc program runs on one thread */
  if (__atomic_exchange_n(&fmn_stop_said, 1, __ATOMIC_ACQ_REL)) {
    struct timespec d;                                              /* the first one ends the process; the limit is for one that cannot */
    d.tv_sec = 2; d.tv_nsec = 0; nanosleep(&d, NULL); _exit(1);
  }
#endif
  fmn_mt_crash_flush();                                             /* the wait for stdout has a limit (T1c-4) */
#else
  fflush(stdout);
#endif
  fputs(message, stderr);
  FMN_CRASHING();
  exit(1);
}

/* ALLOC-FIX: the end of a program whose memory is used up: every allocation of an object, of a slab, of a table or a buffer of the runtime comes
   here when the system gives nothing, and every size that does not fit (fmn_size). Out of line and cold: the callers test the result of a
   system call, never on the path of a free cell. */
static void fmn_oom(void) { fmn_stop("Firmiana: out of memory\n"); }
#endif
