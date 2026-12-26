/* AL-2: the bitmap pool of the MT runtime (fmn_mt_slab.h, fmn_mt_bulk.h): who marks which cell. Large drops by the owner, by another
 * thread (crossed cells: the owner's remote list, marked when the owner drains it) and of cells that never crossed but are of an ended
 * thread's slab (the dropping thread's class list); then several threads that drop each other's trees at once, checked against their
 * sums, also under ThreadSanitizer. Each line of the output is one check. */
#define _POSIX_C_SOURCE 200809L
#undef FMN_NO_BITMAP_POOL           /* this test needs the pool */
#undef FMN_WALK_PLAIN
#define FMN_WALK_PLAIN 0           /* every large walk marks; the history of AL-1b has test_pool_hist.c */
#define FMN_COUNT_OBJECTS 1
#define FMN_BULK_STATS 1
#ifndef FMN_BULK_N
#  define FMN_BULK_N 1000
#endif
#include "fmn_rt.h"
#include "fmn_pool.h"
#include <pthread.h>

static int bad;
#define CHECK(what, c) do { if (c) printf("ok   %s\n", what); else { printf("FAIL %s\n", what); bad = 1; } } while (0)

static fmn_ref cell(unsigned c, fmn_ref tail, uint64_t v) {
  fmn_ref o = (fmn_ref)fmn_alloc(c * 8u, 1, 1);
  unsigned i;
  *(fmn_ref *)(void *)(o + 1) = tail;
  for (i = 2; i < c; i++) ((uint64_t *)(void *)o)[i] = v + i;
  return o;
}
static fmn_ref tail_of(fmn_ref o) { return *(fmn_ref *)(void *)(o + 1); }
static fmn_ref list(unsigned c, size_t n, uint64_t v) { fmn_ref xs = fmn_dup(&fmn_nul0); while (n-- > 0) xs = cell(c, xs, v); return xs; }
static int intact(fmn_ref xs, unsigned c, size_t n, uint64_t v) {
  for (; xs->nptr == 1; xs = tail_of(xs), n--) { unsigned i; for (i = 2; i < c; i++) if (((uint64_t *)(void *)xs)[i] != v + i) return 0; }
  return n == 0;
}
/* the marks of this thread's pages of class c; all of its own slabs and sound (fmn_pool.h) */
static size_t queued(unsigned c, int *sound) {
  size_t n = 0;
  fmn_pg *g;
  for (g = fmn_pool_queue[c]; g != NULL; g = g->next) {
    fmn_slab *s = FMN_SLAB_OF(g);
    uint32_t w, first = (uint32_t)(g - s->pg) * FMN_PG_WORDS;
    if (g->low < first || g->low >= first + FMN_PG_WORDS || g->cls != c || s->owner != fmn_heap_self) *sound = 0;
    for (w = first; w < first + FMN_PG_WORDS; w++) { uint64_t b = s->bits[w]; if (w < g->low && b != 0) *sound = 0; while (b != 0) { b &= b - 1; n++; } }
  }
  return n;
}
static size_t remote_len(fmn_heap *h) { size_t n = 0; void *r = h->remote; while (r != NULL) { n++; r = ((void **)r)[1]; } return n; }
static size_t listed(unsigned c, const fmn_heap *of) { size_t n = 0; void *r = fmn_free_list[c]; while (r != NULL) { n += FMN_SLAB_OF(r)->owner == of; r = *(void **)r; } return n; }

static void run(void *(*f)(void *), void *arg) {
  pthread_t t;
  if (pthread_create(&t, NULL, f, arg) != 0) abort();
  pthread_join(t, NULL);
}

/* ---- one thread after the other ---- */
#define L (10 * FMN_BULK_N)
static size_t th_bulk, th_slabs, th_local;
static int th_ok;
static fmn_ref th_xs;
static fmn_heap *th_heap;
static void *drop_it(void *arg) {                 /* a thread that never allocated (no heap) */
  fmn_drop((fmn_ref)arg);
  th_bulk = fmn_n_bulk; th_slabs = fmn_slab_count; th_local = fmn_free_list[5] != NULL;
  fmn_mt_thread_end();
  return NULL;
}
static void *drop_mixed(void *arg) {              /* one walk over its own cells and another thread's: only its own are marked */
  fmn_ref xs = (fmn_ref)arg;
  size_t i;
  int sound = 1;
  for (i = 0; i < 4 * FMN_BULK_N; i++) {          /* every second cell its own: cell, foreign, cell, foreign... */
    fmn_ref f = xs, o;
    xs = tail_of(f);
    *(fmn_ref *)(void *)(f + 1) = i == 0 ? fmn_dup(&fmn_nul0) : th_xs;
    o = cell(5, f, i); th_xs = o;
  }
  fmn_drop(th_xs);
  th_ok = xs->nptr == 0 && queued(5, &sound) == fmn_n_bulk && sound;
  th_bulk = fmn_n_bulk;
  fmn_mt_thread_end();
  return NULL;
}
static void *make_it(void *arg) {
  th_xs = list(5, *(size_t *)arg, 9); th_heap = fmn_heap_self;
  fmn_mt_thread_end();
  return NULL;
}

static void in_turn(void) {
  size_t m, s, r, u, n = L;
  int sound = 1, ok = 1;
  fmn_ref xs;
  fmn_drop(list(5, FMN_BULK_N, 1)); CHECK("own cells, N objects: none marked", fmn_n_bulk == 0);
  fmn_drop(list(5, FMN_BULK_N + 1, 1)); CHECK("own cells, N + 1 objects: one marked", fmn_n_bulk == 1 && queued(5, &sound) == 1 && sound);
  xs = list(5, L, 2); fmn_cross(xs); m = fmn_n_bulk;
  fmn_drop(xs); CHECK("own cells that crossed and came back: marked", fmn_n_bulk == m + L - FMN_BULK_N && fmn_heap_self->remote == NULL);

  xs = list(6, L, 3); fmn_cross(xs); s = fmn_slab_count; m = fmn_n_bulk;
  run(drop_it, xs);
  CHECK("another thread's walk marks nothing", th_bulk == 0 && th_slabs == 0 && !th_local && fmn_n_bulk == m);
  CHECK("and gives every cell to its owner", remote_len(fmn_heap_self) == L);
  fmn_free_list[6] = NULL;                        /* (loses the rest of the last refill: at most 64 cells) */
  { fmn_ref a = (fmn_ref)fmn_alloc(48, 1, 0);
    CHECK("the owner drains: N cells on the class list, the rest marked", fmn_heap_self->remote == NULL && fmn_n_bulk == m + L - FMN_BULK_N
          && listed(6, fmn_heap_self) == FMN_BULK_N - 1 && queued(6, &sound) == L - FMN_BULK_N && sound);
    fmn_drop(a); }
  for (r = 0; r < 20; r++) {
    xs = list(6, L, r); ok &= intact(xs, 6, L, r); fmn_cross(xs); run(drop_it, xs);
  }
  CHECK("20 rounds: contents hold, no new slab", ok && fmn_slab_count <= s + 1);

  xs = list(5, 4 * FMN_BULK_N, 4); fmn_cross(xs); u = remote_len(fmn_heap_self);
  run(drop_mixed, xs);
  CHECK("a walk over cells of two owners marks its own only", th_ok && th_bulk > 0 && th_bulk <= 4 * FMN_BULK_N);
  CHECK("the other half went to its owner", remote_len(fmn_heap_self) == u + 4 * FMN_BULK_N);

  run(make_it, &n);                               /* cells that never crossed, of a thread that ended */
  ok = intact(th_xs, 5, L, 9); (void)fmn_alloc(40, 1, 0); fmn_live_objects--; m = fmn_n_bulk; u = listed(5, th_heap);
  fmn_drop(th_xs);
  CHECK("an ended thread's cells that never crossed: on this thread's list, not marked", ok && u == 0 && fmn_n_bulk == m
        && listed(5, th_heap) == L && th_heap->remote == NULL);
  xs = list(5, 2 * L, 8); ok = intact(xs, 5, 2 * L, 8); m = fmn_n_bulk;
  fmn_drop(xs);
  CHECK("used again and dropped: only cells of this thread's slabs marked", ok && fmn_n_bulk < m + 2 * L - FMN_BULK_N && queued(5, &sound) > 0 && sound);
}

/* ---- several threads at once: a ring; each builds trees, hands them on and drops what it gets ---- */
#define T 4
#define ROUNDS 60
typedef struct { pthread_mutex_t mu; pthread_cond_t cv; fmn_ref q[ROUNDS]; int n, at; } chan;
static chan ch[T];
static size_t ring_slabs[T];
static int ring_bad;
static void put(chan *c, fmn_ref m) { pthread_mutex_lock(&c->mu); c->q[c->n++] = m; pthread_cond_signal(&c->cv); pthread_mutex_unlock(&c->mu); }
static fmn_ref get(chan *c) {
  fmn_ref m;
  pthread_mutex_lock(&c->mu);
  while (c->at == c->n) pthread_cond_wait(&c->cv, &c->mu);
  m = c->q[c->at++];
  pthread_mutex_unlock(&c->mu);
  return m;
}
/* a random tree over keys, cells of two classes: inserts in random order scatter it */
static fmn_ref insert(fmn_ref t, uint64_t k) {
  fmn_ref n, *at = &t;
  while ((*at)->nptr == 2) at = &((fmn_ref *)(void *)(*at + 1))[k < ((uint64_t *)(void *)*at)[3] ? 0 : 1];
  n = (fmn_ref)fmn_alloc((k & 1) ? 32 : 56, 1, 2);
  ((fmn_ref *)(void *)(n + 1))[0] = fmn_dup(&fmn_nul0); ((fmn_ref *)(void *)(n + 1))[1] = fmn_dup(&fmn_nul0); ((uint64_t *)(void *)n)[3] = k;
  *at = n;
  return t;
}
static uint64_t sum(fmn_ref t) { return t->nptr != 2 ? 0 : ((uint64_t *)(void *)t)[3] + sum(((fmn_ref *)(void *)(t + 1))[0]) + sum(((fmn_ref *)(void *)(t + 1))[1]); }
static void *ring(void *arg) {
  int me = (int)(intptr_t)arg, r;
  uint64_t x = 88172645463325252ull + (uint64_t)me;
  for (r = 0; r < ROUNDS; r++) {
    fmn_ref t = fmn_dup(&fmn_nul0), box, keep = NULL, got;
    uint64_t want = 0;
    size_t i, n = 3 * FMN_BULK_N + (size_t)r;
    for (i = 0; i < n; i++) { uint64_t k; x ^= x << 13; x ^= x >> 7; x ^= x << 17; k = x >> 20; want += k; t = insert(t, k); }
    box = (fmn_ref)fmn_alloc(24, 1, 1); *(fmn_ref *)(void *)(box + 1) = t; ((uint64_t *)(void *)box)[2] = want;
    if (r % 3 == 0) keep = fmn_dup(t);            /* the tree is shared: whoever is last frees it */
    fmn_cross(box);
    put(&ch[(me + 1) % T], box);
    got = get(&ch[me]);
    if (sum(tail_of(got)) != ((uint64_t *)(void *)got)[2]) __atomic_store_n(&ring_bad, 1, __ATOMIC_RELAXED);
    fmn_drop(got);
    if (keep != NULL) { if (sum(keep) != want) __atomic_store_n(&ring_bad, 1, __ATOMIC_RELAXED); fmn_drop(keep); }
    if (r == ROUNDS / 2) ring_slabs[me] = fmn_slab_count;
  }
  { int sound = 1; (void)queued(4, &sound); (void)queued(7, &sound); if (!sound || fmn_slab_count > ring_slabs[me] + 2) __atomic_store_n(&ring_bad, 1, __ATOMIC_RELAXED); }
  fmn_mt_thread_end();
  return NULL;
}

int main(void) {
  pthread_t t[T];
  intptr_t i;
  in_turn();
  for (i = 0; i < T; i++) { pthread_mutex_init(&ch[i].mu, NULL); pthread_cond_init(&ch[i].cv, NULL); }
  for (i = 0; i < T; i++) if (pthread_create(&t[i], NULL, ring, (void *)i) != 0) abort();
  for (i = 0; i < T; i++) pthread_join(t[i], NULL);
  CHECK("four threads drop each other's trees: sums, bitmaps and slab counts", !ring_bad);
  fmn_mt_stats_collect();
  CHECK("nothing live", fmn_live_objects == 0);
  fmn_mt_stacks_free();
  fmn_mt_pool_release_all();
  CHECK("every slab given back", fmn_slab_count == 0 && fmn_heaps == NULL);
  return bad;
}
