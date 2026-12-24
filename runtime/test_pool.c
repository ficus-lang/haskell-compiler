/* AL-1: the pool of fic_pool.h: marked cells, partly free pages, address order, no growth, mixed sizes, frees while a class is being
 * refilled from the bitmaps, against a model. Each line of the output is one check. Also built by TinyC and for wasm32. */
#undef FIC_NO_POOL                  /* test.sh with SAN=1, or with RT_FLAGS=-DFIC_NO_BITMAP_POOL: this test needs the pool, which poisons its free cells */
#undef FIC_NO_BITMAP_POOL
#undef FIC_WALK_PLAIN
#define FIC_WALK_PLAIN 0           /* every large walk marks; the history of AL-1b has test_pool_hist.c */
#define FIC_COUNT_OBJECTS 1
#define FIC_BULK_STATS 1
#ifndef FIC_BULK_N
#  define FIC_BULK_N 1000
#endif
#include "fic_rt.h"
#include "fic_pool.h"

static int bad;
#define CHECK(what, c) do { if (c) printf("ok   %s\n", what); else { printf("FAIL %s\n", what); bad = 1; } } while (0)

/* a cons cell of class c: a reference and c - 2 words, all of them written */
static fic_ref cell(unsigned c, fic_ref tail, uint64_t v) {
  fic_ref o = (fic_ref)fic_alloc(c * 8u, 1, 1);
  unsigned i;
  *(fic_ref *)(void *)(o + 1) = tail;
  for (i = 2; i < c; i++) ((uint64_t *)(void *)o)[i] = v + i;
  return o;
}
static fic_ref tail_of(fic_ref o) { return *(fic_ref *)(void *)(o + 1); }
static fic_ref list(unsigned c, size_t n, uint64_t v) { fic_ref xs = fic_dup(&fic_nul0); while (n-- > 0) xs = cell(c, xs, v); return xs; }
static int intact(fic_ref xs, unsigned c, size_t n, uint64_t v) {
  for (; xs->nptr == 1; xs = tail_of(xs), n--) { unsigned i; for (i = 2; i < c; i++) if (((uint64_t *)(void *)xs)[i] != v + i) return 0; }
  return n == 0;
}
/* the marks of every page of class c on the queue; sound: no mark below the page's first word, the page is of the class */
static size_t queued(unsigned c, int *sound) {
  size_t n = 0;
  fic_pg *g;
  for (g = fic_pool_queue[c]; g != NULL; g = g->next) {
    fic_slab *s = FIC_SLAB_OF(g);
    uint32_t w, first = (uint32_t)(g - s->pg) * FIC_PG_WORDS;
    if (g->low < first || g->low >= first + FIC_PG_WORDS || g->cls != c) *sound = 0;
    for (w = first; w < first + FIC_PG_WORDS; w++) { uint64_t b = s->bits[w]; if (w < g->low && b != 0) *sound = 0; while (b != 0) { b &= b - 1; n++; } }
  }
  return n;
}

static void thresholds(void) {
  size_t m = fic_n_bulk;
  int sound = 1;
  fic_drop(list(4, FIC_BULK_N - 1, 1)); CHECK("N - 1 objects: none marked", fic_n_bulk == m);
  fic_drop(list(4, FIC_BULK_N, 1)); CHECK("N objects: none marked", fic_n_bulk == m);
  fic_drop(list(4, FIC_BULK_N + 1, 1)); CHECK("N + 1 objects: one marked", fic_n_bulk == m + 1);
  CHECK("the queue holds it", queued(4, &sound) == 1 && sound);
}

static void classes(void) {
  unsigned c;
  int content = 1, growth = 1, sound = 1;
  for (c = 2; c <= FIC_MAX_CLASS; c++) {
    size_t n = 20 * FIC_BULK_N, s;
    fic_ref xs = list(c, n, c);
    int r;
    content &= intact(xs, c, n, c); fic_drop(xs);
    s = fic_slab_count;
    for (r = 0; r < 4; r++) { xs = list(c, n, c + 7u); content &= intact(xs, c, n, c + 7u); fic_drop(xs); (void)queued(c, &sound); }
    growth &= fic_slab_count == s;
  }
  CHECK("every class: the cells hold their contents", content);
  CHECK("every class: no new slab while cells are free", growth);
  CHECK("every class: the headers of the pages are sound", sound);
}

/* two lists with interleaved cells, one of `step` cells in the second: the first dies, its cells are used again, then all */
static void partly(unsigned step, const char *what) {
  size_t i, n = 30 * FIC_BULK_N, na = 0, nb = 0, s;
  fic_ref a = fic_dup(&fic_nul0), b = fic_dup(&fic_nul0), d;
  int ok = 1, sound = 1;
  for (i = 0; i < n; i++) if (i % step == 0) { b = cell(5, b, 11); nb++; } else { a = cell(5, a, 22); na++; }
  s = fic_slab_count;
  fic_drop(a); ok &= intact(b, 5, nb, 11); (void)queued(5, &sound);
  a = list(5, na / 2, 33);                                                  /* the pages are half used ... */
  fic_drop(b); (void)queued(5, &sound);                                     /* ... when a second walk marks cells in them */
  d = list(5, na - na / 2 + nb, 44);
  ok &= intact(a, 5, na / 2, 33) && intact(d, 5, na - na / 2 + nb, 44) && fic_slab_count == s && sound;
  fic_drop(a); fic_drop(d);
  CHECK(what, ok);
}

static void order(void) {
  size_t i, down = 0, n = 40 * FIC_BULK_N;
  fic_ref x, *v = (fic_ref *)malloc(n * sizeof *v), xs = fic_dup(&fic_nul0);
  if (v == NULL) abort();
  /* cells of a list linked in a scattered order */
  for (i = 0; i < n; i++) v[i] = cell(6, &fic_nul0, 5);
  for (i = 0; i < n; i++) { x = v[(i * 7919u) % n]; *(fic_ref *)(void *)(x + 1) = xs; xs = x; }
  fic_drop(xs);
  xs = fic_dup(&fic_nul0);
  for (i = 0; i < n; i++) { v[i] = xs = cell(6, xs, 6); }
  for (i = n - n / 2; i < n; i++) if ((uintptr_t)v[i] < (uintptr_t)v[i - 1]) down++;
  CHECK("after a scattered free the cells come back in address order, page by page", down <= n / 2 / ((FIC_PG_BYTES - FIC_SLAB_HEAD) / 48) + 2);
  fic_drop(xs); free(v);
}

/* ---- a random program against a model ---- */
static uint64_t rng = 88172645463325252ull;
static uint64_t rnd(uint64_t n) { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return rng % n; }

/* a tree of n cells of mixed classes (2 references, then words): a drop walks siblings, the explicit stack and leaves */
static fic_ref tree(size_t n, uint64_t v) {
  unsigned c = 3u + (unsigned)rnd(FIC_MAX_CLASS - 2), i;
  size_t l;
  fic_ref o, a, b;
  if (n == 0) return fic_dup(&fic_nul0);
  l = rnd(4) == 0 ? 0 : rnd(n);
  if (n > 64) l = n / 4 + rnd(n / 2);             /* no deep recursion here: at most a few dozen levels */
  a = tree(l, v); b = tree(n - 1 - l, v);
  o = (fic_ref)fic_alloc(c * 8u, 2, 2);
  ((fic_ref *)(void *)(o + 1))[0] = a; ((fic_ref *)(void *)(o + 1))[1] = b;
  for (i = 3; i < c; i++) ((uint64_t *)(void *)o)[i] = v ^ i ^ c;
  return o;
}
static size_t tree_ok(fic_ref o, uint64_t v) {   /* the number of cells, or a very large number */
  unsigned i;
  if (o->nptr == 0) return 0;
  if (o->rc != 1 || o->tag != 2) return (size_t)1 << 28;
  for (i = 3; i < o->cls; i++) if (((uint64_t *)(void *)o)[i] != (v ^ i ^ o->cls)) return (size_t)1 << 28;
  return 1 + tree_ok(((fic_ref *)(void *)(o + 1))[0], v) + tree_ok(((fic_ref *)(void *)(o + 1))[1], v);
}
/* trees of up to 8 N cells of every class live and die in a random order; the slabs stop growing */
#define LIVE 24
static void mixed(void) {
  fic_ref t[LIVE];
  size_t n[LIVE], most = 0, r, i, m = fic_n_bulk, u = fic_n_refill_bits;
  uint64_t v[LIVE];
  int ok = 1, sound = 1;
  unsigned c;
  for (i = 0; i < LIVE; i++) { n[i] = rnd(8 * FIC_BULK_N); v[i] = rnd(1u << 30); t[i] = tree(n[i], v[i]); }
  for (r = 0; r < 400; r++) {
    i = (size_t)rnd(LIVE);
    ok &= tree_ok(t[i], v[i]) == n[i];
    fic_drop(t[i]);
    n[i] = rnd(3) == 0 ? rnd(50) : rnd(8 * FIC_BULK_N); v[i] = rnd(1u << 30); t[i] = tree(n[i], v[i]);
    if (r == 200) most = fic_slab_count;
    if (r % 50 == 0) for (c = 2; c <= FIC_MAX_CLASS; c++) (void)queued(c, &sound);
  }
  for (i = 0; i < LIVE; i++) { ok &= tree_ok(t[i], v[i]) == n[i]; fic_drop(t[i]); }
  CHECK("mixed sizes, random order: every tree is intact when it dies", ok);
  CHECK("mixed sizes: the headers of the pages are sound", sound);
  CHECK("mixed sizes: cells were marked and given out again", fic_n_bulk > m + 100 * FIC_BULK_N && fic_n_refill_bits > u + 50 * FIC_BULK_N);
  CHECK("mixed sizes: the slabs do not go on growing", fic_slab_count <= most + most / 8 + 1);
}

/* a class whose refills come from the bitmaps while its cells are freed one by one and by further large drops: right after each refill
   some of the cells given out die again, and a second list dies while pages are half taken */
static void inside_refill(void) {
  size_t i, n = 40 * FIC_BULK_N, live = 0, s, u;
  fic_ref *v = (fic_ref *)malloc(n * sizeof *v), other = fic_dup(&fic_nul0), xs = fic_dup(&fic_nul0);
  int ok = 1, sound = 1, r;
  if (v == NULL) abort();
  fic_pool_release();                             /* nothing is live: no cells on the class list that would hide the refills */
  for (i = 0; i < n; i++) { if (i & 1) other = cell(4, other, 1); else xs = cell(4, xs, 2); }
  fic_drop(xs);                                   /* every second cell of the pages is marked */
  s = fic_slab_count; u = fic_n_refill_bits;
  for (r = 0; r < 6; r++) {
    for (i = 0; i < n / 2; i++) {
      if (fic_free_list[4] == NULL && live > 40) {        /* this allocation refills; frees on top of the batch, in the page it came from */
        int k;
        fic_ref x = cell(4, &fic_nul0, 7);
        for (k = 0; k < 5; k++) { fic_ref o = v[--live]; ok &= intact(o, 4, 1, 7); fic_drop(o); }
        v[live++] = x;
      }
      if (i == n / 5 && r == 2) { ok &= intact(other, 4, n / 2, 1); fic_drop(other); other = NULL; }     /* a large drop in the middle */
      v[live++] = cell(4, &fic_nul0, 7);
      if (rnd(3) == 0) { size_t k = (size_t)rnd(live); fic_ref o = v[k]; ok &= intact(o, 4, 1, 7); fic_drop(o); v[k] = v[--live]; }
    }
    (void)queued(4, &sound);
    /* the survivors linked into one list: one large drop that marks them again, in pages that are partly taken */
    for (xs = fic_dup(&fic_nul0); live > 0; ) { fic_ref o = v[--live]; ok &= intact(o, 4, 1, 7); *(fic_ref *)(void *)(o + 1) = xs; xs = o; }
    fic_drop(xs); (void)queued(4, &sound);
  }
  free(v);
  CHECK("frees while a class is refilled: contents", ok);
  CHECK("frees while a class is refilled: the headers of the pages are sound", sound);
  CHECK("frees while a class is refilled: from the bitmaps, no new slab", fic_n_refill_bits > u + n / 2 && fic_slab_count == s);
}
/* the pool after a release */
static int again(void) {
  fic_ref xs = list(9, 3 * FIC_BULK_N, 1);
  int ok = fic_slab_count >= 1 && intact(xs, 9, 3 * FIC_BULK_N, 1);
  fic_drop(xs); ok &= fic_live_objects == 0;
  free(fic_dstack); fic_dstack = NULL; fic_dcap = 0; fic_pool_release();
  return ok && fic_slab_count == 0;
}

int main(void) {
  thresholds(); classes();
  partly(2, "half of each page free, used again, freed again");
  partly(300, "nearly all of each page free");
  partly(3, "two thirds of each page free");
  order();
  mixed(); inside_refill();
  CHECK("nothing is live", fic_live_objects == 0);
  free(fic_dstack); fic_dstack = NULL; fic_dcap = 0; fic_pool_release();
  CHECK("released, and used again", again());
  return bad;
}
