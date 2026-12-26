/* shim.c -- the C of the T1c-4 cases (firmiana-tests/t1c4/run.py). The t4_t_* shims (synchronous extern tasks) are deliberately NOT thread
   safe: plain globals, checked to run on the thread of the app's own call. The t4_p_* shims (pure externs) run on any thread. */
#define _GNU_SOURCE
#include "fmn_ffi.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/syscall.h>

static long loop_tid;          /* set by the app's own first call (t4_t_here): the program runs on a thread with a big stack, not the first one */
static int on_main(void) { return syscall(SYS_gettid) == __atomic_load_n(&loop_tid, __ATOMIC_SEQ_CST); }
int t4_t_here(void) { __atomic_store_n(&loop_tid, syscall(SYS_gettid), __ATOMIC_SEQ_CST); return 0; }
static int workers(void) { const char *s = getenv("FMN_WORKERS"); return s != NULL ? atoi(s) : 1; }
static void nap(int64_t ms) { struct timespec t; t.tv_sec = ms / 1000; t.tv_nsec = (long)(ms % 1000) * 1000000L; nanosleep(&t, NULL); }

static int64_t calls, wrong, off_main, inside; static char last[64];      /* plain: ThreadSanitizer sees a call on another thread */
static void enter(void) { calls++; if (inside) wrong++; inside = 1; if (!on_main()) off_main++; }
static void leave(void) { inside = 0; }

int t4_t_add(int64_t a, int64_t b, int64_t *ok) { enter(); *ok = a + b; leave(); return 0; }
int t4_t_name(const char *p, size_t n, int64_t k, fmn_str *ok, fmn_str *err) {          /* String -> Int -> Task String String */
  enter();
  if (n > 40) n = 40;
  memcpy(last, p, n); last[n] = 0;
  if (k % 5 == 0) { *err = fmn_ffi_string("refused", 7); leave(); return 1; }
  strcat(last, "!"); *ok = fmn_ffi_string(last, strlen(last)); leave();
  return 0;
}
int t4_t_unit(void) { enter(); leave(); return 0; }
/* how many calls were made so far; calls that overlapped or ran on another thread than the app's (both 0) */
int t4_t_calls(int64_t *ok) { *ok = calls; return 0; }
int t4_t_wrong(int64_t *ok) { *ok = wrong + off_main; return 0; }
/* blocks the loop thread ms milliseconds */
static int slow_in, slow_n;                        /* atomic: t4_p_in reads them on a worker */
int t4_t_slow(int64_t ms, int64_t *ok) {
  enter(); __atomic_add_fetch(&slow_n, 1, __ATOMIC_SEQ_CST); __atomic_store_n(&slow_in, 1, __ATOMIC_SEQ_CST);
  nap(ms);
  __atomic_store_n(&slow_in, 0, __ATOMIC_SEQ_CST); *ok = ms; leave();
  return 0;
}
int t4_t_slows(int64_t *ok) { *ok = slow_n; return 0; }
/* a call that must not be made */
static int never_n;
int t4_t_never(int64_t x, int64_t *ok) { never_n++; *ok = x; return 0; }
int t4_t_nevers(int64_t *ok) { *ok = never_n; return 0; }
int t4_t_fatal(int64_t x, int64_t *ok) { *ok = x; fputs("t4_t_fatal was called\n", stderr); _exit(99); }

/* blocks the loop thread until a worker calls t4_p_mark: 1 (one thread: 1 at once); after 10 s: 0 */
static int mark;
int t4_t_until(int64_t *ok) {
  int i;
  enter(); *ok = 1;
  if (workers() != 0) { for (i = 0; i < 5000 && !__atomic_load_n(&mark, __ATOMIC_SEQ_CST); i++) nap(2); *ok = i < 5000; }
  leave();
  return 0;
}
int64_t t4_p_mark(int64_t x) { __atomic_store_n(&mark, 1, __ATOMIC_SEQ_CST); return x; }
/* waits (on the caller's thread) until t4_t_slow is in its call; one thread: at once */
int64_t t4_p_in(int64_t x) { int i; if (workers() != 0) for (i = 0; i < 5000 && !__atomic_load_n(&slow_in, __ATOMIC_SEQ_CST); i++) nap(1); return x; }
int64_t t4_p_nap(int64_t ms) { nap(ms); return ms; }
/* a pure extern runs where its process runs: 1 when that is so */
int64_t t4_p_home(int64_t x) { return x * 0 + ((workers() == 0) == on_main()); }
int64_t t4_p_workers(int64_t x) { return x * 0 + workers(); }
/* RN4: fmn_ffi_impl.h's exit "string too long" */
fmn_str t4_p_toolong(int64_t x) { (void)x; return fmn_ffi_string("", (size_t)-1); }
