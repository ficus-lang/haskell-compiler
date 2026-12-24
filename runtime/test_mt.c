/* test_mt.c -- T1c-m: the MT variant of the runtime (fic_rt.h with -DFIC_MT: the fic_mt_*.h files), single program, one extra thread.
 *
 * Checks (output in test_mt.expected): shared and sticky counts, the drop of a shared tree, the exclusive rule, the crossing walk
 * (moved and marked counts) and the deep copy on the T1 shapes, remote free from a second thread and the owner's drain.
 * With -DMT_BENCH it prints timings instead (median of 7, microseconds): the crossing walk against the deep copy on the T1 shapes,
 * the ring of the exclusive rule, remote free and the producer/consumer slab growth with and without it.
 *
 *   cc -std=c99 -O2 -DFIC_MT -DFIC_RC -I . test_mt.c -pthread [-DMT_BENCH]
 * (T1c-1: test_conc.c is the stress test with several threads.) */
#define _POSIX_C_SOURCE 200809L
#ifndef FIC_COUNT_OBJECTS
#define FIC_COUNT_OBJECTS 1        /* RT-PERF2 3: this test reads the allocation counters */
#endif
#include "fic_rt.h"
#include "fic_pool.h"
#include "fic_vector.h"
#include "fic_mt_cross.h"
#include <pthread.h>
#include <time.h>

static int bad;
#define CHECK(what, c) do { if (c) printf("ok   %s\n", what); else { printf("FAIL %s\n", what); bad = 1; } } while (0)

static double now_us(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e6 + t.tv_nsec / 1e3; }

/* ---- the shapes ---- */
static fic_ref mkstr(const char *s) {
  size_t n = strlen(s);
  fic_string *r = (fic_string *)fic_alloc(sizeof(fic_string) + n + 1, FIC_TAG_STRING, 0);
  r->len = r->units = (int64_t)n; r->data = r->bytes;
  memcpy(r->bytes, s, n + 1);
  return &r->h;
}
/* a small record in a constructor: { name : String, x, y, z : Int } */
static fic_ref mkrec(void) {
  fic_ref r = (fic_ref)fic_alloc(8 + 8 + 24, 0, 1);
  ((fic_ref *)(r + 1))[0] = mkstr("a small record field");
  ((int64_t *)(r + 1))[1] = 1; ((int64_t *)(r + 1))[2] = 2; ((int64_t *)(r + 1))[3] = 3;
  return r;
}
/* a Dict node: { left, right, key, value, color }; the empty dict is the static fic_nul0 */
static fic_ref mknode(fic_ref l, fic_ref r, int64_t k) {
  fic_ref n = (fic_ref)fic_alloc(8 + 16 + 24, 1, 2);
  ((fic_ref *)(n + 1))[0] = l; ((fic_ref *)(n + 1))[1] = r;
  ((int64_t *)(n + 1))[2] = k; ((int64_t *)(n + 1))[3] = k * 3; ((int64_t *)(n + 1))[4] = 0;
  return n;
}
static fic_ref mkdict(int64_t lo, int64_t hi) {            /* keys lo..hi-1, balanced */
  int64_t m;
  if (lo >= hi) return fic_dup(&fic_nul0);
  m = lo + (hi - lo) / 2;
  return mknode(mkdict(lo, m), mkdict(m + 1, hi), m);
}
/* a persistent insert of key k (replaces the value): the path is new, the rest is shared with d (borrowed) */
static fic_ref dict_set(fic_ref d, int64_t k) {
  fic_ref l, r;
  int64_t dk;
  if (d->nptr != 2) return mknode(fic_dup(&fic_nul0), fic_dup(&fic_nul0), k);
  l = ((fic_ref *)(d + 1))[0]; r = ((fic_ref *)(d + 1))[1]; dk = ((int64_t *)(d + 1))[2];
  if (k < dk) return mknode(dict_set(l, k), fic_dup(r), dk);
  if (k > dk) return mknode(fic_dup(l), dict_set(r, k), dk);
  { fic_ref n = mknode(fic_dup(l), fic_dup(r), dk); ((int64_t *)(n + 1))[3] = -1; return n; }
}
static fic_ref mklist(int64_t n) {                         /* n strings of 20 bytes */
  fic_ref xs = fic_dup(&fic_nul0);
  char buf[32];
  int64_t i;
  for (i = 0; i < n; i++) {
    fic_ref c = (fic_ref)fic_alloc(8 + 16, 1, 2);
    sprintf(buf, "string number %06lld", (long long)i);
    ((fic_ref *)(c + 1))[0] = mkstr(buf); ((fic_ref *)(c + 1))[1] = xs; xs = c;
  }
  return xs;
}
static fic_ref mkvec(int64_t n) {                          /* a raw Vector Int of n elements */
  fic_ref v = fic_vector_new(n, 8, NULL);
  int64_t i;
  for (i = 0; i < n; i++) FIC_VECTOR_AT(v, int64_t, i) = i;
  FIC_VECTOR(v)->len = n;
  return v;
}
static fic_ref mkpair(fic_ref a, fic_ref b) {
  fic_ref p = (fic_ref)fic_alloc(8 + 16, 0, 2);
  ((fic_ref *)(p + 1))[0] = a; ((fic_ref *)(p + 1))[1] = b;
  return p;
}
static fic_ref mkdag(int64_t n) {                          /* two versions of one Dict: they share all but one path */
  fic_ref d1 = mkdict(0, n), d2 = dict_set(d1, n / 3);
  return mkpair(d1, d2);
}

/* the number of nodes reachable as a tree and the sum of the values (to compare a copy with its original) */
static int64_t tree_sum(fic_ref o, size_t *nodes) {
  int64_t s = 0;
  (*nodes)++;
  if (o->tag == FIC_TAG_STRING) return FIC_STR(o)->len;
  if (o->tag == FIC_TAG_VECTOR) { int64_t i; for (i = 0; i < FIC_VECTOR(o)->len; i++) s += FIC_VECTOR_AT(o, int64_t, i); return s; }
  if (o->tag == 1 && o->nptr == 2 && (o->cls & ~FIC_CLS_CROSSED) == 6) s = ((int64_t *)(o + 1))[3];
  if (o->nptr == 2 && o->tag == 1 && (o->cls & ~FIC_CLS_CROSSED) == 3) {                  /* a list: iterate the tail */
    fic_ref c = o;
    (*nodes)--;
    while (c->nptr == 2) { (*nodes)++; s += tree_sum(((fic_ref *)(c + 1))[0], nodes); c = ((fic_ref *)(c + 1))[1]; }
    (*nodes)++;
    return s;
  }
  { unsigned i; for (i = 0; i < o->nptr; i++) s += tree_sum(((fic_ref *)(o + 1))[i], nodes); }
  return s;
}

/* ---- remote free ---- */
static fic_ref *cells; static size_t ncells; static int adopt;
static void *consumer(void *arg) {
  size_t i;
  double t0 = now_us();
  (void)arg;
  for (i = 0; i < ncells; i++) {
    if (adopt) { unsigned c = cells[i]->cls & ~FIC_CLS_CROSSED; *(void **)cells[i] = fic_free_list[c]; fic_free_list[c] = cells[i]; }   /* no remote free: kept here */
    else fic_free_obj(cells[i]);
  }
  *(double *)arg = now_us() - t0;
  if (!adopt) fic_mt_thread_end();
  return NULL;
}
static double run_consumer(void) {
  pthread_t t; double us = 0;
  if (pthread_create(&t, NULL, consumer, &us) != 0 || pthread_join(t, NULL) != 0) abort();
  return us;
}

static int cmpd(const void *a, const void *b) { double x = *(const double *)a, y = *(const double *)b; return x < y ? -1 : x > y; }
static double med(double *v, int n) { qsort(v, (size_t)n, sizeof *v, cmpd); return v[n / 2]; }

typedef fic_ref (*mk_fn)(void);
static fic_ref mk_rec(void) { return mkrec(); }
static fic_ref mk_dict(void) { return mkdict(0, 100000); }
static fic_ref mk_list(void) { return mklist(100000); }
static fic_ref mk_vec(void) { return mkvec(8 << 20); }
static fic_ref mk_dag(void) { return mkdag(100000); }

#ifdef MT_BENCH
#define REPS 7
static void bench_shape(const char *name, mk_fn mk, int reps) {
  double mv[REPS], sh[REPS], rs[REPS], cp[REPS], fr[REPS];
  size_t moved = 0, marked = 0, nodes = 0;
  int i;
  for (i = 0; i < reps; i++) {
    fic_ref m = mk(), c;
    double t0 = now_us();
    fic_cross(m);                                         /* unique message: everything moves */
    mv[i] = now_us() - t0; moved = fic_x_moved;
    t0 = now_us(); c = fic_deep_copy(m); cp[i] = now_us() - t0;
    nodes = 0; tree_sum(c, &nodes);
    t0 = now_us(); fic_drop(c); fr[i] = now_us() - t0;
    fic_dup(m);                                           /* the sender keeps it: the walk marks it shared */
    t0 = now_us(); fic_cross(m); sh[i] = now_us() - t0; marked = fic_x_marked;
    t0 = now_us(); fic_dup(m); fic_cross(m); rs[i] = now_us() - t0;       /* resend of shared data */
    fic_drop(m); fic_drop(m); fic_drop(m);
  }
  printf("%-14s nodes %8zu moved %8zu marked %8zu | walk move %9.1f  walk share %9.1f  resend %6.2f | copy %9.1f  free copy %9.1f\n",
         name, nodes, moved, marked, med(mv, reps), med(sh, reps), med(rs, reps), med(cp, reps), med(fr, reps));
}
static double ring(int excl, int hops, int64_t n, size_t *copies) {
  fic_ref v = mkvec(n);
  double t0 = now_us();
  int h;
  *copies = 0;
  for (h = 0; h < hops; h++) {
    fic_dup(v); fic_cross(v); fic_drop(v);                /* send while still holding it, then let go: FIC_SHARED | 1 */
    if (excl) v = fic_vector_own(v, "ring");
    else if (v->rc != 1) { fic_ref c = fic_vector_copy(v, FIC_VECTOR(v)->cap); fic_drop(v); v = c; (*copies)++; }
    { int64_t i; for (i = h; i < n; i += 4096) if (FIC_VECTOR_UNIQUE_AT(v, i)) FIC_VECTOR_AT(v, int64_t, i) += 1; else abort(); }
  }
  t0 = now_us() - t0;
  fic_drop(v);
  return t0;
}
static void bench_remote(int rounds, size_t per) {
  int a;
  for (a = 0; a <= 1; a++) {
    size_t s0 = fic_slab_count, r, i;
    double tf = 0, td = 0;
    adopt = a;
    cells = (fic_ref *)malloc(per * sizeof *cells); ncells = per;
    for (r = 0; r < (size_t)rounds; r++) {
      double t0 = now_us();
      for (i = 0; i < per; i++) { cells[i] = (fic_ref)fic_alloc(48, 0, 0); cells[i]->cls |= FIC_CLS_CROSSED; }      /* as a send moves them */
      td += now_us() - t0;
      tf += run_consumer();
    }
    printf("remote free %-6s %d x %zu cells of 48 B: free %.2f ns/cell, alloc+drain %.2f ns/cell, slabs %zu -> %zu (%zu MB)\n",
           a ? "adopt" : "on", rounds, per, tf * 1e3 / ((double)rounds * per), td * 1e3 / ((double)rounds * per), s0, fic_slab_count,
           (fic_slab_count - s0) * (FIC_SLAB_BYTES >> 20));
    free(cells);
  }
}
#endif

int main(void) {
#ifndef MT_BENCH
  /* counts */
  {
    fic_ref s = mkstr("x");
    fic_dup(s); CHECK("local dup", s->rc == 2);
    s->rc |= FIC_SHARED; fic_dup(s); CHECK("shared dup is atomic, flag kept", s->rc == (FIC_SHARED | 3u));
    fic_drop(s); fic_drop_shared(s); CHECK("shared drops", s->rc == (FIC_SHARED | 1u));
    CHECK("exclusive rule reclaims one holder", fic_excl_reclaim(s) && s->rc == 1);
    fic_drop(s);
    fic_dup(&fic_nul0); fic_drop(&fic_nul0); fic_drop_shared(&fic_nul0);
    CHECK("statics are sticky", fic_nul0.rc == FIC_IMMORTAL);
    CHECK("nothing live after counts", fic_live_objects == 0);
  }
  /* crossing walk and copy on the shapes */
  {
    mk_fn mks[5] = { mk_rec, mk_dict, mk_list, mk_vec, mk_dag };
    const char *names[5] = { "record", "dict 1e5", "list of strings", "vector 64 MB", "dag of 2 dicts" };
    int i;
    for (i = 0; i < 5; i++) {
      fic_ref m = mks[i](), c;
      size_t n1 = 0, n2 = 0;
      int64_t s1, s2;
      char what[96];
      fic_cross(m);
      sprintf(what, "%s: unique message moves %zu, marks %zu", names[i], fic_x_moved, fic_x_marked); CHECK(what, fic_x_marked == 0 || i == 4);
      c = fic_deep_copy(m);
      s1 = tree_sum(m, &n1); s2 = tree_sum(c, &n2);
      sprintf(what, "%s: copy equal (%zu nodes)", names[i], n2); CHECK(what, s1 == s2 && n1 == n2);
      fic_drop(c);
      fic_dup(m); fic_cross(m);
      sprintf(what, "%s: kept message marks %zu", names[i], fic_x_marked); CHECK(what, (int32_t)m->rc < 0 && fic_x_marked > 0);
      fic_cross(m); CHECK("resend marks nothing", fic_x_marked == 0 && fic_x_moved == 0);
      fic_drop(m); fic_drop(m);
      sprintf(what, "%s: shared message freed", names[i]); CHECK(what, fic_live_objects == 0);
    }
  }
  /* the exclusive rule at HOIST's entry */
  {
    fic_ref v = mkvec(1000), w;
    fic_dup(v); fic_cross(v); fic_drop(v);
    CHECK("vector shared with one holder", v->rc == (FIC_SHARED | 1u));
    w = fic_vector_own(v, "test");
    CHECK("fic_vector_own reclaims it in place", w == v && v->rc == 1);
    fic_dup(v); fic_cross(v);
    w = fic_vector_own(v, "test");
    CHECK("two holders: copied", w != v && w->rc == 1 && v->rc == (FIC_SHARED | 1u));
    CHECK("FIC_VECTOR_UNIQUE_AT reclaims", FIC_VECTOR_UNIQUE_AT(v, 3) && v->rc == 1);
    fic_drop(v); fic_drop(w);
    CHECK("nothing live after the exclusive rule", fic_live_objects == 0);
  }
  /* remote free */
  {
    size_t i, s0;
    ncells = 10000; cells = (fic_ref *)malloc(ncells * sizeof *cells);
    for (i = 0; i < ncells; i++) { cells[i] = (fic_ref)fic_alloc(200, 0, 0); fic_cross(cells[i]); }   /* a class no other check uses */
    s0 = fic_slab_count;
    run_consumer();
    CHECK("remote frees reach the owner's list", fic_heap_self->remote != NULL);
    for (i = 0; i < ncells; i++) cells[i] = (fic_ref)fic_alloc(200, 0, 0);
    CHECK("the owner takes them back (no new slab)", fic_slab_count == s0 && fic_heap_self->remote == NULL);
    for (i = 0; i < ncells; i++) fic_free_obj(cells[i]);
    free(cells);
  }
#else
  bench_shape("record", mk_rec, REPS);
  bench_shape("dict 1e5", mk_dict, REPS);
  bench_shape("list 1e5 str", mk_list, REPS);
  bench_shape("vector 64 MB", mk_vec, REPS);
  bench_shape("dag 2 dicts", mk_dag, REPS);
  {
    size_t c1, c2;
    double a[REPS], b[REPS]; int i;
    for (i = 0; i < REPS; i++) { a[i] = ring(1, 8, 8 << 20, &c1); b[i] = ring(0, 8, 8 << 20, &c2); }
    printf("ring 8 hops, vector 64 MB: exclusive rule %.1f us (0 copies), without %.1f us (%zu copies)\n", med(a, REPS), med(b, REPS), c2);
  }
  bench_remote(100, 100000);
#endif
  fic_pool_release();
  fic_shutdown();
  return bad;
}
