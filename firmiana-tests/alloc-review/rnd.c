/* REV-3: random programs of allocations, frees, reuses, growth and crossings against the pool (fmn_pool.h, fmn_mt_*.h).
 *   ST: ./rnd SEED STEPS      MT (-DFMN_MT): ./rnd SEED STEPS THREADS GENERATIONS
 * Built by run.py from a copy of the runtime in which FMN_DROP_ALL's registry (fmn_reg_add, fmn_reg_del: called for every object after it was
 * handed out and before its memory goes back) calls the shadow table below, without DROPALL-MT's lock, which would hide races.
 *   - live: one byte for each 8 bytes of a slab, the class of the live cell on it: two live cells never overlap, nothing dies twice, a page
 *     never has cells of two classes;
 *   - the payload of every object is a function of its address (vectors: of the index) and is read again on random paths;
 *   - at a barrier each thread audits its pool: a free cell is in ONE place (class list, bitmap, remote list), none is live, and every cell
 *     carved from a page is live or free (none lost).
 * A generation: THREADS - 1 new threads and the main one; the threads end with objects of their own, which main drops or keeps, as the loop
 * thread does with what the workers leave. */
#define _GNU_SOURCE 1
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stddef.h>
#include <stdint.h>
#ifndef FMN_RC
#define FMN_RC 1
#endif
#define FMN_DROP_ALL 1
#define FMN_BULK_STATS 1
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"
#include "fmn_vector.h"
#if defined(FMN_MT) && !defined(__wasm__)
#  include <pthread.h>
#  define THREADS 1
#endif
#ifndef FMN_MT
#  define FMN_TLS
#  define FMN_CLS_CROSSED 0x80u
#  define FMN_RC_READ(p) ((p)->rc)
#endif
#ifndef FMN_BITMAP_POOL
#  error "this program needs the bitmap pool"
#endif
#define DIE(...) do { fflush(stdout); fprintf(stderr, "RND: " __VA_ARGS__); fputc('\n', stderr); abort(); } while (0)
#define UNITS (FMN_SLAB_BYTES / 8)

/* ---- the shadow ---- */
typedef struct { uintptr_t base; uint8_t live[UNITS], aud[UNITS], pgcls[FMN_SLAB_PGS]; } sh;
#define SHN 4096u
static sh *shtab[SHN];
static sh *sh_of(void *o) {
  uintptr_t b = (uintptr_t)FMN_SLAB_OF(o);
  uint32_t h = (uint32_t)((uint64_t)(b >> 20) * 2654435761u) % SHN;
  for (;;) {
    sh *s = __atomic_load_n(&shtab[h], __ATOMIC_ACQUIRE);
    if (s == NULL) {
      sh *n = (sh *)calloc(1, sizeof(sh));
      if (n == NULL) DIE("no memory for the shadow");
      n->base = b;
      if (__atomic_compare_exchange_n(&shtab[h], &s, n, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) return n;
      free(n);
    }
    if (s->base == b) return s;
    h = (h + 1) % SHN;
  }
}
static long live_n;
static void shadow_born(void *o) {
  unsigned c = ((fmn_hdr *)o)->cls, i;
  uint32_t off = FMN_SLAB_OFF(o);
  sh *s;
  __atomic_add_fetch(&live_n, 1, __ATOMIC_RELAXED);
  if ((c & 0x7Fu) < 2) return;                                       /* malloc'd or huge */
  if ((c & FMN_CLS_CROSSED) || c > FMN_MAX_CLASS) DIE("born with class byte %u", c);
  s = sh_of(o);
  { uint8_t was = __atomic_exchange_n(&s->pgcls[off >> 16], (uint8_t)c, __ATOMIC_RELAXED);
    if (was != 0 && was != c) DIE("page of class %u hands out class %u", was, c); }
  if ((off & 0xFFFFu) + c * 8 > 0x10000u) DIE("cell %p of class %u leaves its page", o, c);
  if (off < FMN_SLAB_HEAD) DIE("cell %p of class %u in the slab's header", o, c);
  for (i = 0; i < c; i++) {
    uint8_t w = __atomic_exchange_n(&s->live[off / 8 + i], (uint8_t)c, __ATOMIC_RELAXED);
    if (w != 0) DIE("cell %p of class %u overlaps a live cell of class %u", o, c, w);
  }
}
static void shadow_dead(void *o) {
  unsigned c = ((fmn_hdr *)o)->cls & 0x7Fu, i;
  uint32_t off = FMN_SLAB_OFF(o);
  sh *s;
  __atomic_sub_fetch(&live_n, 1, __ATOMIC_RELAXED);
  if (c < 2) return;
  s = sh_of(o);
  for (i = 0; i < c; i++) {
    uint8_t w = __atomic_exchange_n(&s->live[off / 8 + i], 0, __ATOMIC_RELAXED);
    if (w != c) DIE("cell %p of class %u dies, the shadow has %u", o, c, w);
  }
}

/* ---- the audit of this thread's pool ---- */
static size_t a_list, a_bits, a_remote;
static void aud1(void *o, unsigned c, const char *where) {
  sh *s = sh_of(o); uint32_t u = FMN_SLAB_OFF(o) / 8; unsigned i;
  if (c < 2 || c > FMN_MAX_CLASS) DIE("%s: free cell %p with class %u", where, o, c);
  if (s->pgcls[u >> 13] != 0 && s->pgcls[u >> 13] != c) DIE("%s: free cell %p of class %u in a page of class %u", where, o, c, s->pgcls[u >> 13]);
  for (i = 0; i < c; i++) {
    if (__atomic_load_n(&s->live[u + i], __ATOMIC_RELAXED) != 0) DIE("%s: free cell %p of class %u is live", where, o, c);
    if (__atomic_exchange_n(&s->aud[u + i], 1, __ATOMIC_RELAXED) != 0) DIE("%s: free cell %p of class %u is in two places", where, o, c);
  }
}
static void audit_mark(void) {
  size_t c, nl = 0, nb = 0, nr = 0;
  for (c = 2; c <= FMN_MAX_CLASS; c++) {
    void *p; fmn_pg *g;
    for (p = fmn_free_list[c]; p != NULL; p = *(void **)p) { aud1(p, (unsigned)c, "class list"); nl++; }
    for (g = fmn_pool_queue[c]; g != NULL; g = g->next) {
      fmn_slab *s = FMN_SLAB_OF(g); uint32_t i = (uint32_t)(g - s->pg), w, b;
      if (g->cls != c || g->low == FMN_PG_NONE || g->low / FMN_PG_WORDS != i) DIE("queue: page header of class %u low %u on queue %u", g->cls, g->low, (unsigned)c);
      for (w = i * FMN_PG_WORDS; w < (i + 1) * FMN_PG_WORDS; w++) for (b = 0; b < 64; b++) if ((s->bits[w] >> b) & 1u) {
        if (w < g->low) DIE("a mark before the page's low word");
        aud1((unsigned char *)s + ((size_t)w * 64 + b) * 8, (unsigned)c, "bitmap"); nb++;
      }
    }
  }
#ifdef FMN_MT
  if (fmn_heap_self != NULL) {
    void *r;
    for (r = __atomic_load_n(&fmn_heap_self->remote, __ATOMIC_ACQUIRE); r != NULL; r = ((void **)r)[1]) { aud1(r, ((fmn_hdr *)r)->cls & 0x7Fu, "remote list"); nr++; }
  }
#endif
  __atomic_add_fetch(&a_list, nl, __ATOMIC_RELAXED); __atomic_add_fetch(&a_bits, nb, __ATOMIC_RELAXED); __atomic_add_fetch(&a_remote, nr, __ATOMIC_RELAXED);
}
/* every carved cell of this thread's slabs is live or free; the marks of the audit cleared */
static void audit_cover(void) {
  uint32_t h, i, u;
  for (h = 0; h < SHN; h++) {
    sh *s = __atomic_load_n(&shtab[h], __ATOMIC_ACQUIRE);
    if (s == NULL) continue;
#ifdef FMN_MT
    if (((fmn_slab *)s->base)->owner != fmn_heap_self) continue;
#endif
    for (i = 0; i < FMN_SLAB_PGS; i++) {
      unsigned c = s->pgcls[i];
      unsigned char *base = (unsigned char *)s->base + i * FMN_PG_BYTES, *p, *end = base + FMN_PG_BYTES;
      if (c == 0) continue;
      if (fmn_pool_bump_end[c] == end) end = fmn_pool_bump[c];
      for (p = i == 0 ? base + FMN_SLAB_HEAD : base; p + c * 8 <= end; p += c * 8) {
        u = FMN_SLAB_OFF(p) / 8;
        if (__atomic_load_n(&s->live[u], __ATOMIC_RELAXED) == 0 && __atomic_load_n(&s->aud[u], __ATOMIC_RELAXED) == 0) DIE("cell %p of class %u is lost", (void *)p, c);
      }
    }
    for (u = 0; u < UNITS; u++) if (__atomic_load_n(&s->aud[u], __ATOMIC_RELAXED)) __atomic_store_n(&s->aud[u], 0, __ATOMIC_RELAXED);
  }
}
#ifdef FMN_MT
static void audit_clear_ended(void) {                                /* main, alone: cells of ended threads' slabs, and slabs without a heap that runs */
  uint32_t h; for (h = 0; h < SHN; h++) if (shtab[h] != NULL) memset(shtab[h]->aud, 0, UNITS);
}
#endif

/* ---- objects ---- */
static FMN_TLS uint64_t rs;
static uint32_t rnd(uint32_t n) { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)((rs >> 16) % n); }
static uint64_t mix(uint64_t a, uint64_t j) { a = (a + j * 0x9E3779B97F4A7C15ull) * 0xBF58476D1CE4E5B9ull; return a ^ (a >> 29); }
#define WORDS(o) ((uint64_t *)(void *)(o))
#define KIDS(o) ((fmn_ref *)(void *)((o) + 1))
#define PWORDS ((unsigned)(sizeof(void *) == 8 ? 1 : 2))             /* references in a word of 8 bytes */
#define CLS(o) ((unsigned)(o)->cls & 0x7Fu)
static void fill(fmn_ref o) { unsigned j, k = 1 + (o->nptr + PWORDS - 1) / PWORDS; for (j = k; j < CLS(o); j++) WORDS(o)[j] = mix((uintptr_t)o, j); }
#define PLAIN 7u
static const uint16_t pair_off[1] = { 8 };
static const fmn_vdesc pair_desc = { 1u, pair_off };                 /* elements of 16 bytes: a number, a reference */
typedef struct { uint64_t n; union { fmn_ref r; uint64_t w; } u; } pair;

/* a random path down from o; everything on it is live and as it was written */
static void check(fmn_ref o) {
  int depth;
  for (depth = 0; depth < 40; depth++) {
    unsigned c = CLS(o), j;
    if (c >= 2 && __atomic_load_n(&sh_of(o)->live[FMN_SLAB_OFF(o) / 8], __ATOMIC_RELAXED) != c) DIE("a reference to the dead cell %p", (void *)o);
    if (o->tag == FMN_TAG_VECTOR) {
      fmn_vector *v = FMN_VECTOR(o); int64_t i;
      if (v->len == 0) return;
      i = rnd((uint32_t)v->len);
      if (v->desc == NULL) { if (((uint64_t *)(void *)v->data)[i] != mix(5, (uint64_t)i)) DIE("vector %p, element %ld: damaged", (void *)o, (long)i); return; }
      if (((pair *)(void *)v->data)[i].n != mix(6, (uint64_t)i)) DIE("vector of pairs %p, element %ld: damaged", (void *)o, (long)i);
      o = ((pair *)(void *)v->data)[i].u.r; continue;
    }
    if (o->tag == FMN_TAG_VEC_REF) { if (FMN_VEC(o)->len == 0) return; o = *(fmn_ref *)(void *)fmn_vec_at(o, rnd((uint32_t)FMN_VEC(o)->len)); continue; }
    if (o->tag != PLAIN) DIE("object %p has tag %u", (void *)o, o->tag);
    for (j = 1 + (o->nptr + PWORDS - 1) / PWORDS; j < c; j++) if (WORDS(o)[j] != mix((uintptr_t)o, j)) DIE("cell %p of class %u, word %u: damaged", (void *)o, c, j);
    if (o->nptr == 0) return;
    o = KIDS(o)[rnd(o->nptr)];
  }
}

#define NR 96
static FMN_TLS fmn_ref root[NR]; static FMN_TLS unsigned nr;
static FMN_TLS unsigned base_c;                                       /* the class this thread likes now */
static unsigned some_class(void) { return rnd(3) ? base_c : 2 + rnd(FMN_MAX_CLASS - 1); }
static fmn_ref leaf(unsigned c) { fmn_ref o = (fmn_ref)fmn_alloc(c * 8u, PLAIN, 0); fill(o); return o; }
static fmn_ref take_root(void) { unsigned i = rnd(nr); fmn_ref r = root[i]; root[i] = root[--nr]; return r; }
static void drop_root(void) { fmn_ref r = take_root(); if (rnd(4) == 0) check(r); fmn_drop(r); }
static void put_root(fmn_ref r) { while (nr >= NR) drop_root(); root[nr++] = r; }
static fmn_ref a_ref(void) {                                          /* a reference to put into an object */
  if (nr != 0) { unsigned k = rnd(8); if (k < 3) return take_root(); if (k < 5) { fmn_ref r = root[rnd(nr)]; fmn_dup(r); return r; } }
  return leaf(some_class());
}
static fmn_ref node(unsigned c, unsigned n) {
  fmn_ref kid[8], o; unsigned i;
  if (n > 8) n = 8;
  if (n > (c - 1) * PWORDS) n = (c - 1) * PWORDS;
  for (i = 0; i < n; i++) kid[i] = a_ref();
  o = (fmn_ref)fmn_alloc(c * 8u, PLAIN, (uint16_t)n);
  for (i = 0; i < n; i++) KIDS(o)[i] = kid[i];
  fill(o); return o;
}
static fmn_ref cell2(unsigned c, fmn_ref a, fmn_ref b) { fmn_ref o = (fmn_ref)fmn_alloc(c * 8u, PLAIN, 2); KIDS(o)[0] = a; KIDS(o)[1] = b; fill(o); return o; }
static fmn_ref tree(int d) { fmn_ref a, b; if (d == 0) return leaf(some_class()); a = tree(d - 1); b = tree(d - 1); return rnd(2) ? cell2(3 + rnd(2), a, b) : cell2(base_c < 3 ? 3 : base_c, b, a); }
/* a list whose cells were made in a scattered order: the cells first, linked by a random walk over them */
static fmn_ref list(unsigned n, int scatter) {
  static FMN_TLS fmn_ref c[4096]; unsigned i; fmn_ref l = leaf(2);
  unsigned k = base_c < 3 ? 3 : base_c;
  if (n > 4096) n = 4096;
  if (!scatter) { while (n-- != 0) l = cell2(k, leaf(2 + rnd(2)), l); return l; }
  for (i = 0; i < n; i++) c[i] = (fmn_ref)fmn_alloc(k * 8u, PLAIN, 2);
  for (i = n; i > 1; i--) { unsigned j = rnd(i); fmn_ref t = c[i - 1]; c[i - 1] = c[j]; c[j] = t; }
  for (i = 0; i < n; i++) { KIDS(c[i])[0] = leaf(2); KIDS(c[i])[1] = l; fill(c[i]); l = c[i]; }
  return l;
}
static fmn_ref vec_push_many(fmn_ref v, unsigned n) {
  while (n-- != 0) {
    int64_t i = FMN_VECTOR(v)->len;
    if (FMN_VECTOR(v)->desc != NULL) { pair p; p.n = mix(6, (uint64_t)i); p.u.w = 0; p.u.r = rnd(2) ? leaf(2 + rnd(6)) : a_ref(); v = fmn_vector_push(&p, v, "rnd"); }
    else { uint64_t x = mix(5, (uint64_t)i); v = fmn_vector_push(&x, v, "rnd"); }
  }
  return v;
}
static fmn_ref vec_new(void) { return rnd(3) == 0 ? fmn_vector_new(rnd(20), 16, &pair_desc) : fmn_vector_new(rnd(40), 8, NULL); }

static void step(void) {
  switch (rnd(22)) {
  case 0: case 1: case 2: put_root(node(some_class(), rnd(5))); break;
  case 3: put_root(tree(1 + (int)rnd(9))); break;
  case 4: put_root(list(1 + rnd(3000), 1)); break;
  case 5: put_root(list(1 + rnd(3000), 0)); break;
  case 6: case 7: put_root(vec_push_many(vec_new(), rnd(300))); break;
  case 8: { unsigned i, n = 1 + rnd(200); fmn_ref v = fmn_vec_new(rnd(8), sizeof(fmn_ref), FMN_TAG_VEC_REF); for (i = 0; i < n; i++) { fmn_ref x = leaf(some_class()); v = fmn_vec_push(v, &x); } put_root(v); break; }
  case 9: if (rnd(20) == 0) put_root(vec_push_many(fmn_vector_new(0, 8, NULL), 200000 + rnd(200000)));       /* past 2 MB: realloc, then a mapping */
          break;
  case 10: { unsigned i, n = 1 + rnd(2000), c = some_class(); static FMN_TLS fmn_ref t[2000];           /* many single frees, out of order */
          for (i = 0; i < n; i++) t[i] = rnd(3) ? leaf(c) : cell2(c < 3 ? 3 : c, leaf(2), leaf(c));
          for (i = n; i > 0; i--) { unsigned j = rnd(i); fmn_drop(t[j]); t[j] = t[i - 1]; }
          break; }
  case 11: case 12: if (nr) { fmn_ref r = root[rnd(nr)]; if (FMN_RC_READ(r) < 1000000u || (int32_t)FMN_RC_READ(r) < 0) { fmn_dup(r); put_root(r); } } break;
  case 13: if (nr) {                                                                  /* taken apart, its cell a token */
          fmn_ref r = take_root();
          if (r->tag == PLAIN && FMN_RC_READ(r) == 1) {
            unsigned i, n = r->nptr, c = rnd(3) ? CLS(r) : some_class(), m; fmn_ref k[8], o;
            for (i = 0; i < n; i++) k[i] = KIDS(r)[i];
            m = n > (c - 1) * PWORDS ? 0 : n;
            o = (fmn_ref)fmn_reuse(r, c * 8u, PLAIN, (uint16_t)m);
            for (i = 0; i < m; i++) KIDS(o)[i] = k[i];
            fill(o);
            for (i = m; i < n; i++) fmn_drop(k[i]);
            put_root(o);
          } else put_root(r);
          } break;
  case 14: if (nr) { fmn_ref r = take_root(); put_root(r->tag == FMN_TAG_VECTOR ? vec_push_many(r, rnd(100)) : r); } break;
  case 15: base_c = 2 + rnd(FMN_MAX_CLASS - 1); break;
  case 16: if (nr) check(root[rnd(nr)]); break;
  case 17: if (rnd(6) == 0) while (nr != 0) drop_root(); break;
  default: if (nr) drop_root(); break;
  }
}

static size_t s_look, s_swept, s_bulk, s_bits, s_fresh;
static void fold(void) {
  __atomic_add_fetch(&s_look, fmn_n_look, __ATOMIC_RELAXED); __atomic_add_fetch(&s_swept, fmn_n_swept, __ATOMIC_RELAXED); __atomic_add_fetch(&s_bulk, fmn_n_bulk, __ATOMIC_RELAXED);
  __atomic_add_fetch(&s_bits, fmn_n_refill_bits, __ATOMIC_RELAXED); __atomic_add_fetch(&s_fresh, fmn_n_refill_fresh, __ATOMIC_RELAXED);
  fmn_n_look = fmn_n_swept = fmn_n_bulk = fmn_n_refill_bits = fmn_n_refill_fresh = 0;
}
static uint64_t seed; static long steps; static int nth = 1, gens = 1;

#ifdef THREADS
/* ---- several threads ---- */
typedef struct { pthread_mutex_t mu; fmn_ref m[64]; int n; char pad[64]; } box;
static box boxes[64];
static pthread_barrier_t bar;
static fmn_ref *left_[64]; static unsigned left_n[64];
static void send(int to) {
  fmn_ref r; box *b = &boxes[to];
  if (nr == 0) return;
  r = take_root(); if (rnd(3) == 0 && nr < NR) { fmn_dup(r); root[nr++] = r; }       /* the sender keeps a reference: shared, else moved */
  fmn_cross(r);
  pthread_mutex_lock(&b->mu);
  if (b->n < 64) { b->m[b->n++] = r; r = NULL; }
  pthread_mutex_unlock(&b->mu);
  if (r != NULL) fmn_drop(r);
}
static void receive(int me) {
  fmn_ref m[64]; int n, i; box *b = &boxes[me];
  pthread_mutex_lock(&b->mu); n = b->n; memcpy(m, b->m, (size_t)n * sizeof(fmn_ref)); b->n = 0; pthread_mutex_unlock(&b->mu);
  for (i = 0; i < n; i++) { check(m[i]); if (rnd(3)) put_root(m[i]); else fmn_drop(m[i]); }
}
static void work(int me, int gen) {
  int part; long i;
  rs = mix(seed * 1000003 + (uint64_t)gen, (uint64_t)me + 1) | 1; base_c = 2 + rnd(FMN_MAX_CLASS - 1);
  for (part = 0; part < 3; part++) {
    for (i = 0; i < steps; i++) { step(); if (nth > 1 && rnd(3) == 0) send((int)rnd((uint32_t)nth)); if (rnd(4) == 0) receive(me); }
    pthread_barrier_wait(&bar); receive(me);
    pthread_barrier_wait(&bar); audit_mark();
    pthread_barrier_wait(&bar); audit_cover();
    pthread_barrier_wait(&bar); if (me == 0) audit_clear_ended();
    pthread_barrier_wait(&bar);
  }
}
typedef struct { int me, gen; } targ;
static void *thread(void *a) {
  int me = ((targ *)a)->me;
  work(me, ((targ *)a)->gen);
  left_[me] = (fmn_ref *)malloc((nr + 1) * sizeof(fmn_ref)); memcpy(left_[me], root, nr * sizeof(fmn_ref)); left_n[me] = nr; nr = 0;    /* objects of its own, not crossed */
  fold(); fmn_mt_thread_end(); return NULL;
}
static void run(void) {
  int g, t; unsigned i;
  pthread_t th[64]; targ a[64];
  pthread_barrier_init(&bar, NULL, (unsigned)nth);
  for (t = 0; t < nth; t++) pthread_mutex_init(&boxes[t].mu, NULL);
  for (g = 0; g < gens; g++) {
    for (t = 1; t < nth; t++) { a[t].me = t; a[t].gen = g; if (pthread_create(&th[t], NULL, thread, &a[t]) != 0) DIE("pthread_create"); }
    work(0, g);
    for (t = 1; t < nth; t++) pthread_join(th[t], NULL);
    for (t = 1; t < nth; t++) { for (i = 0; i < left_n[t]; i++) { check(left_[t][i]); if (rnd(3)) fmn_drop(left_[t][i]); else put_root(left_[t][i]); } free(left_[t]); }
  }
}
#else
static void run(void) {
  long i; int k;
  rs = mix(seed, 1) | 1; base_c = 2 + rnd(FMN_MAX_CLASS - 1);
  for (k = 0; k < 6; k++) { for (i = 0; i < steps; i++) step(); audit_mark(); audit_cover(); }
}
#endif

int main(int argc, char **argv) {
  uint32_t h; size_t u;
  seed = argc > 1 ? strtoull(argv[1], NULL, 10) : 1; steps = argc > 2 ? atol(argv[2]) : 500;
  nth = argc > 3 ? atoi(argv[3]) : 1; gens = argc > 4 ? atoi(argv[4]) : 1;
  if (nth < 1 || nth > 64) return 2;
#ifdef FMN_CHECK
#ifdef FMN_MT
  fmn_mt_dom = FMN_MT_DOM_ANY;
#endif
#endif
  run();
  while (nr != 0) drop_root();
#ifdef FMN_MT
  audit_clear_ended();
#endif
  audit_mark(); audit_cover();
  if (live_n != 0) DIE("%ld objects live at the end", live_n);
  for (h = 0; h < SHN; h++) if (shtab[h] != NULL) { for (u = 0; u < UNITS; u++) if (shtab[h]->live[u] != 0) DIE("a live unit at the end"); free(shtab[h]); shtab[h] = NULL; }
  fold();
  free(fmn_dstack); fmn_dstack = NULL; fmn_dcap = 0;
#ifdef FMN_MT
  fmn_mt_stacks_free(); fmn_mt_pool_release_all();
#else
  fmn_pool_release();
#endif
  printf("ok looks %zu swept %zu marked %zu from-bits %zu fresh %zu audited list %zu bits %zu remote %zu\n", s_look, s_swept, s_bulk, s_bits, s_fresh, a_list, a_bits, a_remote);
  return 0;
}
