/* AL-1b, AL-1c: the history of the large drop walks (fic_walk_hist; fic_pool.h, and fic_mt_hist.h with -DFIC_MT): which walks count as in address
 * order, how many in a row make the walks plain (no marks), when they are judged again, and that the pool neither grows nor mixes cells up when plain and
 * marking walks take turns. Each line of the output is one check. Also built by TinyC, and as an MT program, where each thread has its own. */
#define _POSIX_C_SOURCE 200809L
#undef FIC_NO_POOL
#undef FIC_NO_BITMAP_POOL           /* this test needs the pool */
#define FIC_COUNT_OBJECTS 1
#define FIC_BULK_STATS 1
#define FIC_BULK_N 1000
#include "fic_rt.h"
#include "fic_pool.h"
#ifdef FIC_MT
#  include <pthread.h>
#endif
#define K FIC_WALK_PLAIN
#define S FIC_WALK_SAMPLE
#define R FIC_WALK_RUN
#define L (10 * FIC_BULK_N)

static int bad;
#define CHECK(what, c) do { if (c) printf("ok   %s\n", what); else { printf("FAIL %s\n", what); bad = 1; } } while (0)

static fic_ref cells[L];
/* a list of n cells of class c that a walk frees in the order at(i) of their allocation; after a plain start (fresh cells) that is the
   order of their addresses. b: the class of every second cell */
static fic_ref linked(unsigned c, unsigned b, size_t n, size_t (*at)(size_t, size_t), uint64_t v) {
  size_t i;
  fic_ref xs = fic_dup(&fic_nul0);
  for (i = 0; i < n; i++) { cells[i] = (fic_ref)fic_alloc(((i & 1) ? b : c) * 8u, 1, 1); ((uint64_t *)(void *)cells[i])[2] = v + i; }
  for (i = n; i-- > 0;) { fic_ref o = cells[at(i, n)]; *(fic_ref *)(void *)(o + 1) = xs; xs = o; }
  return xs;
}
static size_t up(size_t i, size_t n) { (void)n; return i; }
static size_t down(size_t i, size_t n) { return n - 1 - i; }
static size_t mixed(size_t i, size_t n) { return i * 3677 % n; }              /* 3677: a prime that does not divide n */
static size_t third(size_t i, size_t n) { size_t m = n / 3; return i < 3 * m ? i % m * 3 + i / m : i; }       /* every third cell */
static uint64_t sum(fic_ref xs) { uint64_t s = 0; for (; xs->nptr == 1; xs = *(fic_ref *)(void *)(xs + 1)) s += ((uint64_t *)(void *)xs)[2]; return s; }
static uint64_t want(size_t n, uint64_t v) { return n * v + (uint64_t)n * (n - 1) / 2; }

/* forget the lists: the next cells are fresh ones, in address order */
static void lists(void) {
  unsigned c;
  for (c = 0; c <= FIC_MAX_CLASS; c++) {
    fic_free_list[c] = NULL;
    while (fic_pool_queue[c] != NULL) { fic_pg *g = fic_pool_queue[c]; g->low = FIC_PG_NONE; fic_pool_queue[c] = g->next; }
    if (fic_pool_bump[c] != NULL) fic_pool_page(c);
  }
}
/* and the history, so that one walk in order is enough for plain ones */
static void fresh(void) { lists(); fic_walk_hist = 0; fic_walk_run = R - 1; fic_n_bulk = 0; }
/* a large walk; the cells that it marked */
static size_t walk(size_t (*at)(size_t, size_t)) { size_t m = fic_n_bulk; lists(); fic_drop(linked(5, 5, L, at, 1)); return fic_n_bulk - m; }
static void small(void) { fic_drop(linked(9, 9, 3, up, 0)); }

static int verdict(unsigned c, unsigned b, size_t (*at)(size_t, size_t)) {      /* 1: judged in order and nothing marked, 0: not and marked */
  fresh();
  fic_drop(linked(c, b, L, at, 1));
  if (fic_walk_hist == K && fic_n_bulk == 0) return 1;
  if (fic_walk_hist == 0 && fic_n_bulk == L - FIC_BULK_N) return 0;
  return -1;
}

static void history(void) {
  int i, ok;
  size_t s, r, m;
  fic_ref xs;
  CHECK("at the start one in order is enough: plain", walk(up) == 0 && fic_walk_hist == K);
  fresh(); fic_drop(linked(5, 5, FIC_BULK_N, up, 1)); CHECK("N objects: not judged", fic_walk_hist == 0);
  CHECK("up and down are in order", verdict(5, 5, up) == 1 && verdict(5, 5, down) == 1 && verdict(12, 12, up) == 1);
  CHECK("two classes, each in order", verdict(4, 7, up) == 1);
  CHECK("mixed up, or every third cell: not in order", verdict(5, 5, mixed) == 0 && verdict(3, 3, mixed) == 0 && verdict(5, 5, third) == 0);
  /* in address order, but the object the walk is judged at is of a class of which it has freed only a few */
  fresh(); xs = fic_dup(&fic_nul0);
  for (i = 2 * FIC_BULK_N; i-- > 0;) { fic_ref o = (fic_ref)fic_alloc(i >= FIC_BULK_N - 50 && i < FIC_BULK_N + 50 ? 48 : 40, 1, 1); *(fic_ref *)(void *)(o + 1) = xs; xs = o; }
  fic_drop(xs);
  CHECK("too few cells of the class at hand: not in order", fic_walk_hist == 0 && fic_n_bulk == FIC_BULK_N);

  verdict(5, 5, up); for (i = 0, ok = 1; i < K; i++) { ok &= fic_walk_hist == K - i; small(); }
  CHECK("K plain walks, small ones too", ok && fic_walk_hist == -S);
  for (i = 0, ok = 1; i < S; i++) { ok &= fic_walk_hist == -S + i; small(); }
  CHECK("then S counted ones; none large: K plain ones again", ok && fic_walk_hist == K);
  m = fic_n_bulk; fic_drop(linked(6, 6, L, mixed, 1)); CHECK("a plain large walk marks nothing", fic_n_bulk == m && fic_walk_hist == K - 1);
  while (fic_walk_hist > 0) small();
  fic_drop(linked(7, 7, L, mixed, 1)); CHECK("a counted one out of order marks, and ends the plain walks", fic_n_bulk == m + L - FIC_BULK_N && fic_walk_hist == 0);
  for (i = 0; i < 3 * K; i++) small();
  CHECK("small walks do not begin them again", fic_walk_hist == 0);

  fresh(); fic_walk_run = 0;
  for (i = 1, ok = 1; i < R; i++) { ok &= walk(i & 1 ? up : down) == L - FIC_BULK_N && fic_walk_hist == 0; small(); }
  CHECK("fewer than R in order: they mark", ok);
  ok = walk(mixed) == L - FIC_BULK_N && fic_walk_hist == 0;
  for (i = 1; i < R; i++) ok &= walk(up) == L - FIC_BULK_N && fic_walk_hist == 0;
  CHECK("one out of order: counted from the start again", ok);
  CHECK("the R-th in a row is plain", walk(up) == 0 && fic_walk_hist == K);
  while (fic_walk_hist > 0) small();
  CHECK("judged again and in order: K plain ones at once", walk(down) == 0 && fic_walk_hist == K);
  while (fic_walk_hist > 0) small();
  CHECK("judged again and not: R in a row are needed again", walk(mixed) == L - FIC_BULK_N && fic_walk_hist == 0 && (R == 1 || (walk(up) == L - FIC_BULK_N && fic_walk_hist == 0)));

  fresh(); s = fic_slab_count;
  for (r = 0, ok = 1; r < 60; r++) {
    fic_ref ys;
    xs = linked(5, 8, L, r % 20 < 10 ? up : mixed, r); ys = linked(5, 5, L / 2, r % 7 < 3 ? mixed : down, r);
    ok &= sum(xs) == want(L, r) && sum(ys) == want(L / 2, r);
    fic_drop(xs); ok &= sum(ys) == want(L / 2, r); fic_drop(ys);
  }
  CHECK("60 rounds of both kinds: contents hold, no growth", ok && fic_slab_count <= s + 2);
}

#ifdef FIC_MT
static int th_ok;
static void *other(void *arg) {
  (void)arg;
  th_ok = fic_walk_hist == 0 && fic_walk_run == R - 1;
  fic_drop(linked(5, 5, L, mixed, 1)); th_ok &= fic_walk_hist == 0 && fic_n_bulk == L - FIC_BULK_N;
  fic_mt_thread_end();
  return NULL;
}
#endif

int main(void) {
  history();
#ifdef FIC_MT
  { pthread_t t;
    verdict(5, 5, up); if (pthread_create(&t, NULL, other, NULL) != 0) abort();
    pthread_join(t, NULL); if (!th_ok || fic_walk_hist != K) bad = 1; }
  fic_mt_stats_collect();
#endif
  CHECK("nothing live", !bad && fic_live_objects == 0);
#ifdef FIC_MT
  fic_mt_stacks_free(); fic_mt_pool_release_all();
#else
  fic_pool_release();
#endif
  return bad;
}
