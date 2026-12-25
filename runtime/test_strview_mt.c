/* test_strview_mt.c -- STR-3: suffix views (fic_strview.h) in the MT runtime, under ThreadSanitizer and AddressSanitizer (test.sh).
     1. the crossing walk reaches the parent of a view: moved with it, or marked shared when the sender still holds it; sizes and copies;
     2. sticky globals: a view and its parent, the sweep frees both once;
     3. threads: views of one text sent to four threads, which take them apart (slice, uncons, the position cache) while the sender lets
        go of the text and of its own views: the last drop, on whatever thread, frees the text. */
#define _POSIX_C_SOURCE 200809L
#ifndef FIC_COUNT_OBJECTS
#define FIC_COUNT_OBJECTS 1        /* RT-PERF2 3: this test reads the allocation counters */
#endif
#include "fic_rt.h"
#include "fic_pool.h"
#include "fic_mt_cross.h"
#include "fic_base.h"
#include "fic_string.h"
#include "fic_num.h"
#include "fic_format.h"
#include "fic_closure.h"
#include "fic_case.h"
#include "fic_strview.h"
#include "fic_ustring.h"
#include <pthread.h>

#define THREADS 4
#define ROUNDS  60
#define CHARS   2000

static int bad, worker_bad;
#define CHECK(what, c) do { if (c) printf("ok   %s\n", what); else { printf("FAIL %s\n", what); bad = 1; } } while (0)
#define WCHECK(c) do { if (!(c)) __atomic_store_n(&worker_bad, __LINE__, __ATOMIC_RELAXED); } while (0)
#define PARENT(v) (FIC_STRVIEW(v)->parent)

static fic_ref text(int ascii) {
  static const uint32_t cs[4] = { 0x61u, 0xE9u, 0x4E2Du, 0x1F600u };
  char *buf = (char *)malloc(CHARS * 4), *o = buf;
  int i;
  fic_ref r;
  for (i = 0; i < CHARS; i++) o += fic_us_put(o, ascii ? 0x61u + (uint32_t)(i % 26) : cs[i % 4]);
  r = fic_str_new(buf, (int64_t)(o - buf));
  free(buf);
  return r;                                                /* five units for the four characters: 5 * k is the start of one */
}

/* one round: every thread gets a list of two views, or a view of its own; the barrier makes the drops of main run against the reads */
static fic_ref inbox[THREADS];
static pthread_barrier_t bar;
static int64_t sum_of(fic_ref s) { const unsigned char *p = (const unsigned char *)FIC_STR(s)->data, *e = p + FIC_STR(s)->len; int64_t n = 0; while (p < e) n += fic_us_get(&p); return n; }
static int64_t walk(fic_ref s) {                            /* s consumed: uncons to the end */
  uint32_t c;
  fic_ref rest = NULL;
  int64_t n = 0;
  while (fic_us_uncons(s, &c, &rest)) { n += c; fic_drop(s); s = rest; }
  fic_drop(s);
  return n;
}
static void *worker(void *arg) {
  int me = (int)(intptr_t)arg, r;
  for (r = 0; r < ROUNDS; r++) {
    fic_ref v, w;
    int64_t n, i, want;
    int h;
    pthread_barrier_wait(&bar);
    v = inbox[me];
    n = FIC_STR(v)->units; want = sum_of(v);
    for (i = 0; i < n; i += 97) { fic_ref x = fic_us_slice(i, n, v); fic_us_at(x, 5, &h); WCHECK(FIC_STR(x)->units == n - i); fic_drop(x); }
    w = fic_us_slice(0, n, v);
    WCHECK(walk(w) == want);
    if (r % 2) { fic_ref y = fic_dup(v); fic_drop(v); v = y; }
    WCHECK(walk(v) == want);
    pthread_barrier_wait(&bar);
  }
  fic_mt_thread_end();
  return NULL;
}
static size_t live_now(void) { fic_mt_stats_collect(); return fic_live_objects; }

int main(void) {
  {
    fic_ref s = text(1), v = fic_us_slice(10, CHARS, s), c;
    fic_drop(s);
    fic_cross(v);
    CHECK("a view that holds its text alone: both move", fic_x_moved == 2 && fic_x_marked == 0 && v->rc == 1 && PARENT(v)->rc == 1);
    CHECK("the size of a view", fic_obj_bytes(v) == sizeof(fic_strview) && fic_obj_bytes(PARENT(v)) == sizeof(fic_string) + CHARS + 1);
    c = fic_deep_copy(v);
    CHECK("its deep copy owns its text", c->nptr == 0 && FIC_STR(c)->data == FIC_STR(c)->bytes && fic_str_eq(c, v) && FIC_STR(c)->units == FIC_STR(v)->units);
    fic_drop(c);
    s = fic_dup(PARENT(v));
    fic_cross(v);
    CHECK("the sender holds the text: the view moves, the text is marked shared", v->rc == 1 && s->rc == (FIC_SHARED | 2u));
    fic_drop(v);
    CHECK("the view gives its count back", s->rc == (FIC_SHARED | 1u));
    v = fic_us_slice(10, CHARS, s);
    fic_dup(v); fic_cross(v);
    CHECK("the sender holds the view: both are marked", v->rc == (FIC_SHARED | 2u) && s->rc == (FIC_SHARED | 2u));
    fic_drop(s); fic_drop(v); fic_drop(v);
    CHECK("nothing live", live_now() == 0);
  }
  {
    fic_ref g[2], x;
    g[0] = text(0); g[1] = fic_us_slice(5, FIC_STR(g[0])->units, g[0]);
    fic_drop(g[0]); g[0] = g[1]; g[1] = fic_dup(g[0]);        /* two globals, one view; the text has no other holder */
    fic_mt_stick(g, 2);
    x = fic_us_slice(10, FIC_STR(g[0])->units, g[0]);
    CHECK("a sticky view: its text is sticky too, also as the parent of a new view", FIC_IS_STICKY(g[0]) && FIC_IS_STICKY(PARENT(g[0])) && PARENT(x) == PARENT(g[0]));
    fic_drop(x); fic_us_release();
    fic_mt_unstick(g, 2);
    CHECK("the sweep frees the view and its text once", live_now() == 0);
  }
  {
    pthread_t t[THREADS];
    int i, r;
    pthread_barrier_init(&bar, NULL, THREADS + 1);
    for (i = 0; i < THREADS; i++) if (pthread_create(&t[i], NULL, worker, (void *)(intptr_t)i) != 0) abort();
    for (r = 0; r < ROUNDS; r++) {
      fic_ref s = text(r % 3 == 0), v = fic_us_slice(5, FIC_STR(s)->units, s);
      int h;
      fic_us_at(v, 100, &h);                               /* this thread's cache holds the text (when it is not ASCII) */
      for (i = 0; i < THREADS; i++) {
        inbox[i] = r % 4 == 3 ? fic_dup(v) : fic_us_slice(5 * (i + 1), FIC_STR(s)->units, s);
        if (inbox[i]->nptr != 1) abort();
        fic_cross(inbox[i]);
      }
      if (r % 2) fic_drop(s);
      pthread_barrier_wait(&bar);
      if (!(r % 2)) fic_drop(s);                           /* against the reads of the others */
      WCHECK(walk(v) > 0);
      pthread_barrier_wait(&bar);
    }
    for (i = 0; i < THREADS; i++) pthread_join(t[i], NULL);
    pthread_barrier_destroy(&bar);
    fic_us_release();
    if (worker_bad) printf("line %d\n", worker_bad);
    CHECK("views of one text taken apart by four threads while the sender lets go", !worker_bad);
    CHECK("nothing live in the sum of the threads' counters", live_now() == 0);
  }
#ifndef FIC_NO_POOL
  fic_mt_pool_release_all();
#endif
  fic_shutdown();
  return bad;
}
