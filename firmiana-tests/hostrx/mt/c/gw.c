/* T1c-4 (firmiana-tests/hostrx/mt_cases.py): a synchronous extern task that is not thread safe, and says when it runs on another thread than
   the program's (gw_here is called by the update's command first). */
#include "fmn_ffi.h"
#include <pthread.h>
#include <stdlib.h>
#include <time.h>
static pthread_t home;
static int64_t sum;
int gw_here(int64_t *ok) { home = pthread_self(); *ok = 0; return 0; }
int gw_add(int64_t x, int64_t *ok) { sum += x; *ok = pthread_equal(home, pthread_self()) ? x : -1000000; return 0; }

/* scene 5: calls that must not start once their process was seen Killed. The flags are atomic: the gw_p_ ones run on a worker */
static int in_slow, marked; static int64_t late;
static void nap(int64_t ms) { struct timespec t; t.tv_sec = ms / 1000; t.tv_nsec = (long)(ms % 1000) * 1000000L; nanosleep(&t, NULL); }
static int workers(void) { const char *s = getenv("FMN_WORKERS"); return s != NULL ? atoi(s) : 1; }
static int is_marked(void) { return __atomic_load_n(&marked, __ATOMIC_SEQ_CST); }
int gw_reset(int64_t *ok) { late = 0; __atomic_store_n(&in_slow, 0, __ATOMIC_SEQ_CST); __atomic_store_n(&marked, 0, __ATOMIC_SEQ_CST); *ok = 0; return 0; }
/* blocks the program thread until the mark, at most ms on one thread and 20 s with workers: 1 when the mark came */
int gw_slow(int64_t ms, int64_t *ok) {
  int64_t i, n = workers() == 0 ? ms : 20000;
  __atomic_store_n(&in_slow, 1, __ATOMIC_SEQ_CST);
  for (i = 0; i < n && !is_marked(); i += 2) nap(2);
  *ok = is_marked();
  return 0;
}
int gw_second(int64_t x, int64_t *ok) { if (is_marked()) late += 1; *ok = x; return 0; }
int gw_start(int64_t x, int64_t *ok, fmn_ffi_pending pt) { (void)pt; if (is_marked()) late += 100; *ok = x; return 0; }
int gw_late(int64_t *ok) { *ok = late; return 0; }
int64_t gw_p_in(int64_t x) { int i; if (workers() != 0) for (i = 0; i < 10000 && !__atomic_load_n(&in_slow, __ATOMIC_SEQ_CST); i++) nap(1); return x; }
int64_t gw_p_mark(int64_t x) { __atomic_store_n(&marked, 1, __ATOMIC_SEQ_CST); return x; }
int64_t gw_p_nap(int64_t ms) { nap(ms); return ms; }
