/* test_strgrow_mt.c -- STR-4: strings that grow in place (fmn_strgrow.h) in the MT runtime, under ThreadSanitizer and AddressSanitizer (test.sh).
     1. one thread: a string with room crosses: moved with its room, its deep copy has none; marked shared it is copied, not changed; a short
        cell that crossed keeps its text to itself; the position cache of this thread lets go;
     2. threads: each worker appends, prepends and joins to a string that moved to it (from malloc, and a mapping over 2 MB) and to one that the
        sender and the other workers hold and read; the position cache of every worker holds the shared text meanwhile. All of
        them join one shared list. The text of the sender never changes, the strings of the workers are right, and nothing is live at the end. */
#define _POSIX_C_SOURCE 200809L
#ifndef FMN_COUNT_OBJECTS
#define FMN_COUNT_OBJECTS 1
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
#include "fmn_strgrow.h"
#include "fmn_strgrow_join.h"
#include <pthread.h>

#define THREADS 4
#define ROUNDS  40

static int bad, worker_bad;
#define CHECK(what, c) do { if (c) printf("ok   %s\n", what); else { printf("FAIL %s\n", what); bad = 1; } } while (0)
#define WCHECK(c) do { if (!(c)) __atomic_store_n(&worker_bad, __LINE__, __ATOMIC_RELAXED); } while (0)
#define ROOM(s) (FMN_STR(s)->data != FMN_STR(s)->bytes)

static fmn_ref tok(void) { return fmn_str_new("ab\xC3\xA9g", 5); }                      /* four units, five bytes */
static fmn_ref build(int n) { fmn_ref s = fmn_str_new("", 0), t = tok(); while (n-- > 0) s = fmn_str_append_l(s, t); fmn_drop(t); return s; }
static int right(fmn_ref s, int64_t n) {                                               /* n times the text of tok */
  const char *d = FMN_STR(s)->data;
  int64_t i;
  if (FMN_STR(s)->len != 5 * n || FMN_STR(s)->units != 4 * n || d[5 * n] != 0) return 0;
  for (i = 0; i < n; i++) if (memcmp(d + 5 * i, "ab\xC3\xA9g", 5) != 0) return 0;
  return 1;
}

/* concat [ t, s ], or concat [ s, t ]: s consumed */
static fmn_ref joined(fmn_ref s, fmn_ref t, int last) {
  fmn_ref none = fmn_str_new("", 0), r;
  fmn_dup(t);
  r = fmn_us_join_r(none, fmn_us_cons_cell(last ? t : s, fmn_us_cons_cell(last ? s : t, fmn_nil()))); fmn_drop(none);
  return r;
}

static fmn_ref inbox[THREADS], shared, list;
static pthread_barrier_t bar;
static void *worker(void *arg) {
  int me = (int)(intptr_t)arg, r, i, h;
  for (r = 0; r < ROUNDS; r++) {
    fmn_ref t = tok(), s, mine;
    int64_t n;
    pthread_barrier_wait(&bar);
    s = inbox[me]; mine = shared;                                                       /* one count of each is this worker's */
    n = FMN_STR(s)->len / 5;
    WCHECK(right(s, n) && right(mine, 200));
    fmn_us_at(mine, 401, &h);                                                           /* this thread's cache holds the shared text */
    for (i = 0; i < 300; i++) { s = i % 5 == 4 ? joined(s, t, i & 1) : i % 3 ? fmn_str_append_l(s, t) : fmn_str_append_r(t, s); }
    WCHECK(right(s, n + 300));
    for (i = 0; i < 100; i++) { mine = i % 5 == 0 ? joined(mine, t, i & 1) : i % 3 ? fmn_str_append_l(mine, t) : fmn_str_append_r(t, mine); if (i % 10 == 0) fmn_us_at(mine, 401, &h); }
    WCHECK(right(mine, 300));
    { fmn_ref none = fmn_str_new("", 0), j = fmn_us_join_r(none, list); WCHECK(right(j, 401)); fmn_drop(j); fmn_drop(none); }      /* all the threads join the same list */
    fmn_cross(s); inbox[me] = s;                                                        /* back to the sender */
    fmn_drop(mine); fmn_drop(t);
    pthread_barrier_wait(&bar);
  }
  fmn_mt_thread_end();
  return NULL;
}
static size_t live_now(void) { fmn_mt_stats_collect(); return fmn_live_objects; }

int main(void) {
  {
    fmn_ref s = build(300), t = tok(), c, d, e[3];
    int h;
    CHECK("a long string has room", ROOM(s) && right(s, 300));
    fmn_cross(s);
    CHECK("it moves with its room", fmn_x_moved == 1 && s->rc == 1 && ROOM(s));
    c = fmn_deep_copy(s);
    CHECK("its deep copy has none", !ROOM(c) && right(c, 300));
    fmn_drop(c);
    s = fmn_str_append_l(s, t);
    CHECK("and it grows after the move", right(s, 301));
    c = fmn_dup(s); fmn_cross(c);
    CHECK("held by the sender: marked shared", s->rc == (FMN_SHARED | 2u));
    d = FMN_STR(s)->data == NULL ? NULL : fmn_str_append_l(c, t);
    CHECK("a shared text is copied", d != s && right(s, 301) && right(d, 302) && s->rc == (FMN_SHARED | 1u));
    d = fmn_str_append_r(t, d); fmn_drop(d);
    d = fmn_str_append_l(s, t);
    CHECK("also with one count left", right(d, 302));
    fmn_us_at(d, 401, &h);
    d = fmn_str_append_l(d, t);
    CHECK("the position cache lets go", fmn_us_cs == NULL && ROOM(d) && right(d, 303));
    fmn_drop(d);
    c = build(21);
    for (h = 0; h < 3; h++) e[h] = fmn_str_new(FMN_STR(c)->data, 105);                    /* neighbours in the pool */
    s = e[1]; fmn_cross(s);
    CHECK("a short cell that crossed", (s->cls & FMN_CLS_CROSSED) != 0);
    for (h = 0; h < 8; h++) s = fmn_str_append_l(s, t);
    s = fmn_str_append_r(t, s);
    CHECK("is copied, not filled past its end", right(s, 30) && right(e[0], 21) && right(e[2], 21));
    fmn_drop(c); fmn_drop(e[0]); fmn_drop(e[2]);
    fmn_drop(s); fmn_drop(t); fmn_us_release();
    CHECK("nothing live", live_now() == 0);
  }
  {
    pthread_t t[THREADS];
    int i, r;
    pthread_barrier_init(&bar, NULL, THREADS + 1);
    for (i = 0; i < THREADS; i++) pthread_create(&t[i], NULL, worker, (void *)(intptr_t)i);
    for (r = 0; r < ROUNDS; r++) {
      fmn_ref keep;
      int n = r == ROUNDS / 2 ? 500000 : 60 + r;                                        /* once over 2 MB: a mapping of its own */
      keep = shared = build(200);
      for (i = 0; i < THREADS; i++) { inbox[i] = i % 2 ? build(60 + r) : build(n); fmn_cross(inbox[i]); fmn_dup(keep); }
      fmn_cross(keep);
      list = fmn_us_cons_cell(build(400), fmn_us_cons_cell(tok(), fmn_nil()));          /* one count for each worker, none for this thread */
      for (i = 1; i < THREADS; i++) fmn_dup(list);
      fmn_cross(list);
      pthread_barrier_wait(&bar);
      for (i = 0; i < 50; i++) if (!right(keep, 200)) bad = 1;                          /* the workers append to their counts of it now */
      pthread_barrier_wait(&bar);
      if (!right(keep, 200)) bad = 1;
      fmn_drop(keep);
      for (i = 0; i < THREADS; i++) { fmn_ref u = tok(), s = fmn_str_append_l(inbox[i], u); if (!right(s, (i % 2 ? 60 + r : n) + 301)) bad = 1; fmn_drop(s); fmn_drop(u); }
    }
    for (i = 0; i < THREADS; i++) pthread_join(t[i], NULL);
    fmn_us_release();
    CHECK("threads: the sender's text never changes, the workers' strings are right", !bad && __atomic_load_n(&worker_bad, __ATOMIC_RELAXED) == 0);
    CHECK("nothing live at the end", live_now() == 0);
  }
  return bad;
}
