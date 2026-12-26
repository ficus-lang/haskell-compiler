/* test_strview_mt.c -- STR-3: suffix views (fmn_strview.h) in the MT runtime, under ThreadSanitizer and AddressSanitizer (test.sh).
     1. the crossing walk reaches the parent of a view: moved with it, or marked shared when the sender still holds it; sizes and copies;
     2. sticky globals: a view and its parent, the sweep frees both once;
     3. threads: views of one text sent to four threads, which take them apart (slice, uncons, the position cache) while the sender lets
        go of the text and of its own views: the last drop, on whatever thread, frees the text. */
#define _POSIX_C_SOURCE 200809L
#ifndef FMN_COUNT_OBJECTS
#define FMN_COUNT_OBJECTS 1        /* RT-PERF2 3: this test reads the allocation counters */
#endif
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_mt_cross.h"
#include "fmn_base.h"
#include "fmn_string.h"
#include "fmn_num.h"
#include "fmn_format.h"
#include "fmn_closure.h"
#include "fmn_case.h"
#include "fmn_strview.h"
#include "fmn_ustring.h"
#include <pthread.h>

#define THREADS 4
#define ROUNDS  60
#define CHARS   2000

static int bad, worker_bad;
#define CHECK(what, c) do { if (c) printf("ok   %s\n", what); else { printf("FAIL %s\n", what); bad = 1; } } while (0)
#define WCHECK(c) do { if (!(c)) __atomic_store_n(&worker_bad, __LINE__, __ATOMIC_RELAXED); } while (0)
#define PARENT(v) (FMN_STRVIEW(v)->parent)

static fmn_ref text(int ascii) {
  static const uint32_t cs[4] = { 0x61u, 0xE9u, 0x4E2Du, 0x1F600u };
  char *buf = (char *)malloc(CHARS * 4), *o = buf;
  int i;
  fmn_ref r;
  for (i = 0; i < CHARS; i++) o += fmn_us_put(o, ascii ? 0x61u + (uint32_t)(i % 26) : cs[i % 4]);
  r = fmn_str_new(buf, (int64_t)(o - buf));
  free(buf);
  return r;                                                /* five units for the four characters: 5 * k is the start of one */
}

/* one round: every thread gets a list of two views, or a view of its own; the barrier makes the drops of main run against the reads */
static fmn_ref inbox[THREADS];
static pthread_barrier_t bar;
static int64_t sum_of(fmn_ref s) { const unsigned char *p = (const unsigned char *)FMN_STR(s)->data, *e = p + FMN_STR(s)->len; int64_t n = 0; while (p < e) n += fmn_us_get(&p); return n; }
static int64_t walk(fmn_ref s) {                            /* s consumed: uncons to the end */
  uint32_t c;
  fmn_ref rest = NULL;
  int64_t n = 0;
  while (fmn_us_uncons(s, &c, &rest)) { n += c; fmn_drop(s); s = rest; }
  fmn_drop(s);
  return n;
}
static void *worker(void *arg) {
  int me = (int)(intptr_t)arg, r;
  for (r = 0; r < ROUNDS; r++) {
    fmn_ref v, w;
    int64_t n, i, want;
    int h;
    pthread_barrier_wait(&bar);
    v = inbox[me];
    n = FMN_STR(v)->units; want = sum_of(v);
    for (i = 0; i < n; i += 97) { fmn_ref x = fmn_us_slice(i, n, v); fmn_us_at(x, 5, &h); WCHECK(FMN_STR(x)->units == n - i); fmn_drop(x); }
    w = fmn_us_slice(0, n, v);
    WCHECK(walk(w) == want);
    if (r % 2) { fmn_ref y = fmn_dup(v); fmn_drop(v); v = y; }
    WCHECK(walk(v) == want);
    pthread_barrier_wait(&bar);
  }
  fmn_mt_thread_end();
  return NULL;
}
static size_t live_now(void) { fmn_mt_stats_collect(); return fmn_live_objects; }

int main(void) {
  {
    fmn_ref s = text(1), v = fmn_us_slice(10, CHARS, s), c;
    fmn_drop(s);
    fmn_cross(v);
    CHECK("a view that holds its text alone: both move", fmn_x_moved == 2 && fmn_x_marked == 0 && v->rc == 1 && PARENT(v)->rc == 1);
    CHECK("the size of a view", fmn_obj_bytes(v) == sizeof(fmn_strview) && fmn_obj_bytes(PARENT(v)) == sizeof(fmn_string) + CHARS + 1);
    c = fmn_deep_copy(v);
    CHECK("its deep copy owns its text", c->nptr == 0 && FMN_STR(c)->data == FMN_STR(c)->bytes && fmn_str_eq(c, v) && FMN_STR(c)->units == FMN_STR(v)->units);
    fmn_drop(c);
    s = fmn_dup(PARENT(v));
    fmn_cross(v);
    CHECK("the sender holds the text: the view moves, the text is marked shared", v->rc == 1 && s->rc == (FMN_SHARED | 2u));
    fmn_drop(v);
    CHECK("the view gives its count back", s->rc == (FMN_SHARED | 1u));
    v = fmn_us_slice(10, CHARS, s);
    fmn_dup(v); fmn_cross(v);
    CHECK("the sender holds the view: both are marked", v->rc == (FMN_SHARED | 2u) && s->rc == (FMN_SHARED | 2u));
    fmn_drop(s); fmn_drop(v); fmn_drop(v);
    CHECK("nothing live", live_now() == 0);
  }
  {
    fmn_ref g[2], x;
    g[0] = text(0); g[1] = fmn_us_slice(5, FMN_STR(g[0])->units, g[0]);
    fmn_drop(g[0]); g[0] = g[1]; g[1] = fmn_dup(g[0]);        /* two globals, one view; the text has no other holder */
    fmn_mt_stick(g, 2);
    x = fmn_us_slice(10, FMN_STR(g[0])->units, g[0]);
    CHECK("a sticky view: its text is sticky too, also as the parent of a new view", FMN_IS_STICKY(g[0]) && FMN_IS_STICKY(PARENT(g[0])) && PARENT(x) == PARENT(g[0]));
    fmn_drop(x); fmn_us_release();
    fmn_mt_unstick(g, 2);
    CHECK("the sweep frees the view and its text once", live_now() == 0);
  }
  {
    pthread_t t[THREADS];
    int i, r;
    pthread_barrier_init(&bar, NULL, THREADS + 1);
    for (i = 0; i < THREADS; i++) if (pthread_create(&t[i], NULL, worker, (void *)(intptr_t)i) != 0) abort();
    for (r = 0; r < ROUNDS; r++) {
      fmn_ref s = text(r % 3 == 0), v = fmn_us_slice(5, FMN_STR(s)->units, s);
      int h;
      fmn_us_at(v, 100, &h);                               /* this thread's cache holds the text (when it is not ASCII) */
      for (i = 0; i < THREADS; i++) {
        inbox[i] = r % 4 == 3 ? fmn_dup(v) : fmn_us_slice(5 * (i + 1), FMN_STR(s)->units, s);
        if (inbox[i]->nptr != 1) abort();
        fmn_cross(inbox[i]);
      }
      if (r % 2) fmn_drop(s);
      pthread_barrier_wait(&bar);
      if (!(r % 2)) fmn_drop(s);                           /* against the reads of the others */
      WCHECK(walk(v) > 0);
      pthread_barrier_wait(&bar);
    }
    for (i = 0; i < THREADS; i++) pthread_join(t[i], NULL);
    pthread_barrier_destroy(&bar);
    fmn_us_release();
    if (worker_bad) printf("line %d\n", worker_bad);
    CHECK("views of one text taken apart by four threads while the sender lets go", !worker_bad);
    CHECK("nothing live in the sum of the threads' counters", live_now() == 0);
  }
#ifndef FMN_NO_POOL
  fmn_mt_pool_release_all();
#endif
  fmn_shutdown();
  return bad;
}
