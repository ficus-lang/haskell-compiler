/* fic_mt_exit.h -- T1c-3 (docs/notes/T1C-3-REVIEW.md S4): every end of an MT program with workers that is not main's return. Not a header of
 * its own: Ficus.Mono.MtExit puts it first in the C of a program with Concurrent's MT scheduler.
 *
 * exit(1) on a worker would flush and tear down the streams beside live threads (a line another thread writes is cut) and two threads
 * could call it at once. So in these programs `exit` is fic_mt_exit (fic_mt_stop.h): one thread wins, takes stdout so that no thread is
 * inside a line, flushes it and calls _exit. The macro comes after every system header the runtime names (they declare exit): the list
 * below must hold them all (ficus-tests/t1c3r/run.py checks the generated C). C of the user's shims is compiled on its own: its exit is
 * the library's. */
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)               /* T1c-4: fic_mt_clock.h, the count of the cores */
#  define _DARWIN_C_SOURCE 1
#endif
#define FIC_MT_EXIT_H 1
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#ifndef _WIN32
#  include <poll.h>
#endif
#include <pthread.h>
#if defined(__POPCNT__) && (defined(__x86_64__) || defined(__i386__)) && defined(__GNUC__) && !defined(__TINYC__) && !defined(FIC_NO_POPCNT_CHECK)
#  include <cpuid.h>                                                /* INTEG-27: fic_rt.h's popcount check (RT-PERF1) reads it after the exit macro */
#endif
#ifndef __wasi__                                                    /* an #error there; fic_io.h reads it under the same condition */
#  include <signal.h>
#endif
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#ifdef _WIN32                                                      /* WIN-B: those of fic_win*.h; the lock of a stream (fic_debug.h) */
#  include <corecrt_startup.h>
#  include <io.h>
#  include <process.h>
#  include <stdarg.h>
#  include <wchar.h>
#  define flockfile(f) _lock_file(f)
#  define funlockfile(f) _unlock_file(f)
#endif
#if defined(__linux__)
#  include <sys/mman.h>                                             /* fic_rt.h: the mappings of huge blocks */
#endif
#if defined(__SANITIZE_ADDRESS__)                                   /* fic_rt.h: poisoned pool cells (test builds) */
#  include <sanitizer/asan_interface.h>
#elif defined(__has_feature)
#  if __has_feature(address_sanitizer)
#    include <sanitizer/asan_interface.h>
#  endif
#endif
static void fic_mt_exit(int code) __attribute__((noreturn, unused));
static void fic_mt_exit_lib(int code) __attribute__((noreturn, unused));
static void fic_mt_exit_lib(int code) { exit(code); }              /* the library's: a program that runs on one thread */
static void fic_mt_crash_flush(void) __attribute__((unused));
#define exit fic_mt_exit
