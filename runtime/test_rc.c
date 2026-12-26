/* Standalone tests of the reference counts and the generic drop of fmn_rt.h (STAGE4-PLAN S1): dup/drop, immortal
   objects, uniqueness, the explicit stack (no C recursion: test.sh runs this under `ulimit -s 256`), long lists of Ints,
   strings and lists, degenerate trees to the left and to the right, a PAP chain, closures, vectors, wide objects.
   Every test checks fmn_live_objects against the value before it. Build and run: runtime/test.sh
   Variants (test.sh): -DFMN_DROP_ALL (smaller sizes, the layout check of fmn_shutdown), -DFMN_STATS -DFMN_CHECK. */
#ifndef FMN_COUNT_OBJECTS
#define FMN_COUNT_OBJECTS 1        /* RT-PERF2 3: this test reads the allocation counters */
#endif
#include "fmn_rt.h"
#include "fmn_pool.h"

static int failures = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL line %d: %s\n", __LINE__, #c); failures++; } } while (0)

#if defined(FMN_DROP_ALL) || defined(SMALL)
#  define BIG 100000
#else
#  define BIG 10000000
#endif

/* ---- the shapes of generated objects: references first, then scalars ---- */
typedef struct { fmn_hdr h; fmn_ref tail; int64_t head; } icell;               /* List Int: nptr 1 */
typedef struct { fmn_hdr h; fmn_ref head; fmn_ref tail; } pcell;               /* List of references: nptr 2 */
typedef struct { fmn_hdr h; fmn_ref left; fmn_ref right; int64_t v; } tnode;    /* a tree: nptr 2 */
typedef struct { fmn_hdr h; const fmn_code *code; fmn_ref r0; int64_t s0; } kclo; /* a closure with one reference, one scalar */
typedef struct { fmn_hdr h; fmn_ref r[255]; } wide;

static fmn_ref mk_icell(int64_t head, fmn_ref tail) {
  icell *c = (icell *)fmn_alloc(sizeof(icell), 1u, 1);
  c->tail = tail; c->head = head;
  return &c->h;
}
static fmn_ref mk_pcell(fmn_ref head, fmn_ref tail) {
  pcell *c = (pcell *)fmn_alloc(sizeof(pcell), 1u, 2);
  c->head = head; c->tail = tail;
  return &c->h;
}
static fmn_ref mk_str(const char *s) {
  size_t n = strlen(s);
  fmn_string *r = (fmn_string *)fmn_alloc(sizeof(fmn_string) + n + 1, FMN_TAG_STRING, 0);
  r->len = r->units = (int64_t)n; r->data = r->bytes;
  memcpy(r->bytes, s, n + 1);
  return &r->h;
}
static fmn_ref mk_tnode(fmn_ref l, fmn_ref r, int64_t v) {
  tnode *t = (tnode *)fmn_alloc(sizeof(tnode), 0u, 2);
  t->left = l; t->right = r; t->v = v;
  return &t->h;
}

int main(void) {
  size_t base = fmn_live_objects;
  int64_t i;

  /* counts: dup, drop, uniqueness, sharing */
  { fmn_ref a = mk_str("a"), b = mk_icell(1, NULL);
    b->nptr = 0;                                                       /* no reference to release */
    CHECK(fmn_live_objects == base + 2 && a->rc == 1 && fmn_is_unique(a));
    CHECK(fmn_dup(a) == a && a->rc == 2 && !fmn_is_unique(a));
    CHECK(FMN_DUP(a) == a && a->rc == 3);
    fmn_drop(a); fmn_drop(a);
    CHECK(fmn_is_unique(a) && FMN_CHECK_UNIQUE(a) == a && fmn_live_objects == base + 2);
    fmn_drop(a); fmn_drop(b);
    CHECK(fmn_live_objects == base); }

  /* a shared child stays alive until its last owner is gone */
  { fmn_ref s = mk_str("shared"), x = mk_pcell(FMN_DUP(s), &fmn_nul0), y = mk_pcell(s, &fmn_nul0);
    CHECK(s->rc == 2 && fmn_live_objects == base + 3);
    fmn_drop(x); CHECK(s->rc == 1 && fmn_live_objects == base + 2);
    fmn_drop(y); CHECK(fmn_live_objects == base); }

  /* immortal (static) objects are counted like any other and never freed; they are never unique */
  { static fmn_hdr st = { FMN_IMMORTAL, 5u, 0, 0 };
    fmn_ref l;
    fmn_dup(&st); fmn_dup(&st);
    l = mk_pcell(&st, &st);                                            /* a heap cell that owns two counts of a static child */
    CHECK(st.rc == FMN_IMMORTAL + 2 && !fmn_is_unique(&st));
    fmn_dup(&st); fmn_dup(&st); fmn_drop(&st); fmn_drop(&st);
    fmn_drop(l);                                                       /* releases both counts */
    CHECK(st.rc == FMN_IMMORTAL && fmn_live_objects == base); }

  /* nullary singletons as the end of a list */
  { fmn_ref l = mk_pcell(mk_str("x"), mk_pcell(mk_str("y"), &fmn_nul0));
    CHECK(fmn_live_objects == base + 4);
    fmn_drop(l);
    CHECK(fmn_live_objects == base); }

  /* a list of BIG Ints: nptr 1, a leaf head */
  { fmn_ref l = &fmn_nul0;
    for (i = 0; i < BIG; i++) l = mk_icell(i, l);
    CHECK(fmn_live_objects == base + (size_t)BIG);
    fmn_drop(l);
    CHECK(fmn_live_objects == base); printf("ok list of Ints\n"); }

  /* a list of BIG strings: each head dies as the cell dies (a leaf: freed at once, no stack) */
  { fmn_ref l = &fmn_nul0;
    for (i = 0; i < BIG; i++) l = mk_pcell(mk_str(i % 2 ? "odd" : "even"), l);
    CHECK(fmn_live_objects == base + 2 * (size_t)BIG);
    fmn_drop(l);
    CHECK(fmn_live_objects == base); printf("ok list of strings\n"); }

  /* a list of BIG lists of two Ints: the head list dies, then the tail (the case that overflows a recursive drop) */
  { fmn_ref l = &fmn_nul0;
    for (i = 0; i < BIG; i++) l = mk_pcell(mk_icell(i, mk_icell(-i, &fmn_nul0)), l);
    CHECK(fmn_live_objects == base + 3 * (size_t)BIG);
    fmn_drop(l);
    CHECK(fmn_live_objects == base && fmn_dtop == 0); printf("ok list of lists\n"); }

  /* a list that holds BIG/10 lists that are each 10 deep and then a few shared cells: shared tails survive */
  { fmn_ref tailshared = mk_icell(7, mk_icell(8, &fmn_nul0)), l = &fmn_nul0, keep;
    for (i = 0; i < BIG / 10; i++) l = mk_pcell(mk_icell(i, FMN_DUP(tailshared)), l);
    keep = FMN_DUP(tailshared);
    fmn_drop(tailshared);
    fmn_drop(l);
    CHECK(fmn_live_objects == base + 2 && keep->rc == 1);
    fmn_drop(keep);
    CHECK(fmn_live_objects == base); printf("ok shared tails\n"); }

  /* degenerate trees: a spine to the left, to the right */
  { fmn_ref t = &fmn_nul1;
    for (i = 0; i < BIG; i++) t = mk_tnode(t, &fmn_nul1, i);
    CHECK(fmn_live_objects == base + (size_t)BIG);
    fmn_drop(t);
    CHECK(fmn_live_objects == base);
    t = &fmn_nul1;
    for (i = 0; i < BIG; i++) t = mk_tnode(&fmn_nul1, t, i);
    fmn_drop(t);
    CHECK(fmn_live_objects == base && fmn_dtop == 0); printf("ok degenerate trees\n"); }

  /* a zigzag tree (alternating left and right) and a complete tree of strings: both children die */
  { fmn_ref t = &fmn_nul1;
    for (i = 0; i < BIG; i++) t = (i & 1) ? mk_tnode(t, mk_tnode(&fmn_nul1, &fmn_nul1, 0), i) : mk_tnode(mk_tnode(&fmn_nul1, &fmn_nul1, 0), t, i);
    fmn_drop(t);
    CHECK(fmn_live_objects == base);
    { fmn_ref d = mk_str("leaf"); int k;
      for (k = 0; k < 16; k++) d = mk_pcell(d, FMN_DUP(d));            /* a DAG: depth 16, 2^16 paths, 17 objects */
      CHECK(fmn_live_objects == base + 17);
      fmn_drop(d);
      CHECK(fmn_live_objects == base && fmn_dtop == 0); }
    printf("ok zigzag tree, shared DAG\n"); }

  /* a chain of partial applications: each holds the next one and a string argument (mask bit 0 only, one scalar) */
  { fmn_ref p = mk_str("base");
    for (i = 0; i < BIG; i++) {
      fmn_pap *q = (fmn_pap *)fmn_alloc(sizeof(fmn_pap) + 2 * sizeof(fmn_word), FMN_TAG_PAP, 1);
      q->code = NULL; q->fun = p; q->mask = 1u; q->nargs = 2;
      q->args[0].p = mk_str("arg"); q->args[1].i = i;                  /* a reference and a scalar that must not be released */
      p = &q->h;
    }
    CHECK(fmn_live_objects == base + 1 + 2 * (size_t)BIG);
    fmn_drop(p);
    CHECK(fmn_live_objects == base); printf("ok PAP chain\n"); }

  /* a closure: references first (after the code pointer), then scalars; a closure without references is a leaf */
  { kclo *k = (kclo *)fmn_alloc(sizeof(kclo), FMN_TAG_CLOSURE, 1);
    k->code = NULL; k->r0 = mk_str("captured"); k->s0 = 12345;
    CHECK(fmn_live_objects == base + 2);
    fmn_drop(&k->h);
    CHECK(fmn_live_objects == base);
    k = (kclo *)fmn_alloc(sizeof(kclo), FMN_TAG_CLOSURE, 0);
    k->code = NULL; k->r0 = NULL; k->s0 = 1;
    fmn_drop(&k->h);
    CHECK(fmn_live_objects == base); }

  /* vectors: references are released, raw elements are not looked at; a vector in a vector */
  { fmn_ref v = fmn_vec_new(1000, sizeof(fmn_ref), FMN_TAG_VEC_REF), w = fmn_vec_new(10, sizeof(int64_t), FMN_TAG_VEC_RAW);
    for (i = 0; i < 1000; i++) { fmn_ref s = mk_str("e"); v = fmn_vec_push(v, &s); }
    for (i = 0; i < 10; i++) { int64_t x = i * 1000003; w = fmn_vec_push(w, &x); }
    { fmn_ref outer = fmn_vec_new(2, sizeof(fmn_ref), FMN_TAG_VEC_REF), c = fmn_vec_copy(v);   /* the copy shares the strings */
      CHECK(FMN_VEC(v)->len == 1000 && c != v);
      outer = fmn_vec_push(outer, &v); outer = fmn_vec_push(outer, &c);
      CHECK(fmn_live_objects == base + 1000 + 3 + 1);
      fmn_drop(outer);
      CHECK(fmn_live_objects == base + 1); }                           /* only w is left */
    fmn_drop(w);
    CHECK(fmn_live_objects == base); printf("ok vectors\n"); }

  /* a vector of BIG/10 lists: the children die one after the other, each with its own chain */
  { fmn_ref v = fmn_vec_new(100, sizeof(fmn_ref), FMN_TAG_VEC_REF);
    for (i = 0; i < 100; i++) {
      fmn_ref l = &fmn_nul0; int64_t j;
      for (j = 0; j < BIG / 100; j++) l = mk_icell(j, l);
      v = fmn_vec_push(v, &l);
    }
    fmn_drop(v);
    CHECK(fmn_live_objects == base); printf("ok vector of lists\n"); }

  /* a wide object: 255 reference words, half of them the same child */
  { wide *w = (wide *)fmn_alloc(sizeof(wide), 2u, 255);
    fmn_ref shared = mk_str("w");
    for (i = 0; i < 255; i++) w->r[i] = (i % 2) ? FMN_DUP(shared) : mk_str("u");
    fmn_drop(shared);
    CHECK(fmn_live_objects == base + 1 + 1 + 128);
    fmn_drop(&w->h);
    CHECK(fmn_live_objects == base); printf("ok wide object\n"); }

  /* a drop started while another drop runs (a kernel dropping from a callback) leaves the stack as it was: simulated by
     dropping inside a loop that builds structure between drops, with the stack holding pending siblings */
  { fmn_ref t = &fmn_nul1;
    for (i = 0; i < 1000; i++) t = mk_tnode(mk_tnode(&fmn_nul1, &fmn_nul1, 0), t, i);
    { size_t top = fmn_dtop;
      fmn_drop(t);
      CHECK(fmn_dtop == top); }
    CHECK(fmn_live_objects == base); printf("ok stack mark\n"); }

#ifdef FMN_DROP_ALL
  /* leave three objects (a cell, its string, a closure) alive: the layout check of fmn_shutdown accepts them and frees them */
  { fmn_ref s = mk_str("left over"), c = mk_pcell(s, &fmn_nul0);
    kclo *k = (kclo *)fmn_alloc(sizeof(kclo), FMN_TAG_CLOSURE, 1);
    k->code = NULL; k->r0 = FMN_DUP(c); k->s0 = 3;
    CHECK(fmn_live_objects == base + 3);
    CHECK(fmn_shutdown() == 0);
    CHECK(fmn_live_objects == 0); }
#else
  CHECK(fmn_shutdown() == 0);
#endif

  if (failures) { printf("%d failure(s)\n", failures); return 1; }
  printf("rc tests ok\n");
  return 0;
}
