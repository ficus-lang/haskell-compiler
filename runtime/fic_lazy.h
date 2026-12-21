/* fic_lazy.h -- Ficus LAZY-1a: the memoized cell of the `Lazy` module (overlay/Lazy.elm; docs/LAZY-DESIGN.md; Ficus.Mono.Lazy).
 * Emitted after fic_closure.h only by programs that call one of its kernels. The JavaScript twin is runtime/fic_lazy.js.
 *
 * The cell: { header, slot, state }. The slot is one word of the closure ABI right after the header, so the generic walks of
 * fic_rt.h (release, the FIC_DROP_ALL check) see it through `nptr`, which says whether the slot holds a reference now:
 *   THUNK    the slot is the closure `() -> a`                              nptr 1
 *   FORCING  the closure is being called; the slot is empty                  nptr 0
 *   VALUE    the slot is the value (a struct is boxed, FIC_TAG_BOX)          nptr 1 when the value is a reference, else 0
 *   CLEARED  test builds only (fic_lazy_sever): the value was taken out      nptr 0
 * Forcing a cell in FORCING is the reentrancy crash. A cell is never matched, reused or written in place by the compiler; the only
 * write is the force, which no holder can observe except through lazyValue, whose result is owned. One thread (T1-D12 ST mode):
 * the multi-threaded force (a CAS on the state) is part of T1c. */
#ifndef FIC_LAZY_H
#define FIC_LAZY_H

#define FIC_TAG_LAZY 0xFFF2u
#ifndef FIC_MT
#else
FIC_STATIC_ASSERT(FIC_TAG_LAZY == FIC_MT_TAG_LAZY, lazy_tag_mt);   /* the sticky walk knows the tag (fic_mt_cross.h) */
#endif

enum { FIC_LAZY_THUNK, FIC_LAZY_FORCING, FIC_LAZY_VALUE, FIC_LAZY_CLEARED };

typedef struct fic_lazy { fic_hdr h; fic_word slot; uint32_t state; uint32_t spare; } fic_lazy;
FIC_STATIC_ASSERT(offsetof(fic_lazy, slot) == 8, lazy_slot);

#define FIC_LAZY_CRASH_TEXT "Lazy.lazyValue: the value was needed while it was being computed (its thunk forces itself)"

static void fic_lazy_crash(void) {
  fputs(FIC_LAZY_CRASH_TEXT "\n", stderr);
  FIC_CRASHING();
  exit(1);
}

/* makeLazy: consumes the closure */
static FIC_UNUSED fic_ref fic_lazy_make(fic_ref thunk) {
  fic_lazy *z = (fic_lazy *)fic_alloc(sizeof(fic_lazy), (uint16_t)FIC_TAG_LAZY, 1);
  z->slot = fic_w_p(thunk);
  z->state = FIC_LAZY_THUNK; z->spare = 0;
  return &z->h;
}

#ifndef FIC_MT
/* lazyValue: borrows the cell; the result is owned (a reference gets a count of its own). `isref`: the value is a reference at this
   key (a struct is boxed by the caller's class, as a closure word) */
static FIC_UNUSED fic_word fic_lazy_value(fic_ref c, int isref) {
  fic_lazy *z = (fic_lazy *)c;
  fic_word v;
  if (z->state == FIC_LAZY_VALUE) {
    v = z->slot;
    if (isref) FIC_RC_DUP(v.p);
    return v;
  }
  if (z->state != FIC_LAZY_THUNK) fic_lazy_crash();
  {
    fic_ref f = z->slot.p;
    z->state = FIC_LAZY_FORCING; z->h.nptr = 0; z->slot = fic_w_p(NULL);
    v = fic_ap1_own(f, 0u, fic_w_b(0));          /* the thunk's call consumes it: the cell held its only count */
    z->slot = v; z->h.nptr = isref ? 1 : 0; z->state = FIC_LAZY_VALUE;
    if (isref) FIC_RC_DUP(v.p);
    return v;
  }
}
#else
#include "fic_mt_lazy.h"
#endif

#if defined(FIC_DROP_ALL) || defined(FIC_STATS)
/* Test builds drop the globals at the end. A global may reach its own cell through the value of that cell (`x = makeLazy (\() -> T x)`:
   Elm accepts the self reference of a top-level value under a lambda), a cycle the counts cannot free. Before the globals are dropped,
   every VALUE cell reachable from them is cleared: the walk first collects the cells (a visited set), then sets them all CLEARED, and
   only then drops the values taken out, so that no freed object is visited. */
static void **fic_lz_seen, **fic_lz_stack, **fic_lz_cells;
static size_t fic_lz_seen_cap, fic_lz_seen_n, fic_lz_stack_n, fic_lz_stack_cap, fic_lz_cells_n, fic_lz_cells_cap;

static void fic_lz_push(void ***a, size_t *n, size_t *cap, void *p) {
  if (*n == *cap) {
    size_t nc = *cap == 0 ? 256 : *cap * 2;
    void **na = (void **)realloc(*a, nc * sizeof(void *));
    if (na == NULL) abort();
    *a = na; *cap = nc;
  }
  (*a)[(*n)++] = p;
}

static int fic_lz_visit(void *p) {                /* 1 when p is new */
  size_t i, m;
  if (fic_lz_seen_n * 2 >= fic_lz_seen_cap) {
    size_t oc = fic_lz_seen_cap, nc = oc == 0 ? 1024 : oc * 2;
    void **old = fic_lz_seen, **nt = (void **)calloc(nc, sizeof(void *));
    if (nt == NULL) abort();
    fic_lz_seen = nt; fic_lz_seen_cap = nc; fic_lz_seen_n = 0;
    for (i = 0; i < oc; i++) if (old[i] != NULL) (void)fic_lz_visit(old[i]);
    free(old);
  }
  m = fic_lz_seen_cap - 1;
  for (i = ((uintptr_t)p >> 3) * 0x9E3779B1u & m; fic_lz_seen[i] != NULL; i = (i + 1) & m) if (fic_lz_seen[i] == p) return 0;
  fic_lz_seen[i] = p; fic_lz_seen_n++;
  return 1;
}

static void fic_lz_kid(void *k) {
#ifndef FIC_MT
  if (k == NULL || ((fic_hdr *)k)->rc >= FIC_IMMORTAL / 2) return;      /* a static object holds no cell */
#else
  if (k == NULL || FIC_IS_STATIC((fic_hdr *)k)) return;      /* a static object holds no cell */
#endif
  if (fic_lz_visit(k)) fic_lz_push(&fic_lz_stack, &fic_lz_stack_n, &fic_lz_stack_cap, k);
}

/* a root (a reference path of a global) */
static FIC_UNUSED void fic_lazy_sever_root(fic_ref r) { fic_lz_kid(r); }

static FIC_UNUSED void fic_lazy_sever_run(void) {
  size_t i;
  while (fic_lz_stack_n > 0) {
    fic_hdr *o = (fic_hdr *)fic_lz_stack[--fic_lz_stack_n];
    switch (o->tag) {
    case FIC_TAG_VEC_REF: {
      fic_vec *v = FIC_VEC(o);
      int64_t j;
      for (j = 0; j < v->len; j++) fic_lz_kid(*(fic_ref *)(void *)(v->data + (size_t)j * v->esize));
      break; }
    case FIC_TAG_VEC_RAW: case FIC_TAG_STRING:
      break;
    case FIC_TAG_VECTOR: {
      fic_vector *v = FIC_VECTOR(o);
      const fic_vdesc *d = v->desc;
      if (d != NULL) {
        unsigned char *e = v->data;
        int64_t j;
        uint32_t k;
        for (j = 0; j < v->len; j++, e += v->esize)
          for (k = 0; k < d->nref; k++) fic_lz_kid(*(fic_ref *)(void *)(e + d->off[k]));
      }
      break; }
    case FIC_TAG_PAP: {
      fic_pap *p = (fic_pap *)o;
      uint32_t j;
      fic_lz_kid(p->fun);
      for (j = 0; j < p->nargs; j++) if ((p->mask >> j) & 1u) fic_lz_kid(p->args[j].p);
      break; }
    default: {
      char *kid = (char *)(o + 1);
      unsigned j, n = o->nptr;
      size_t stride = FIC_KID_STRIDE(o);
      if (o->tag == FIC_TAG_LAZY && ((fic_lazy *)o)->state == FIC_LAZY_VALUE)
        fic_lz_push(&fic_lz_cells, &fic_lz_cells_n, &fic_lz_cells_cap, o);
      if (o->tag == FIC_TAG_CLOSURE) kid += sizeof(void *);
      for (j = 0; j < n; j++) fic_lz_kid(*(fic_ref *)(void *)(kid + j * stride));
      break; }
    }
  }
  /* clear every collected cell first (a cell freed by the drops below then has no reference left), then drop the values */
  for (i = 0; i < fic_lz_cells_n; i++) {
    fic_lazy *z = (fic_lazy *)fic_lz_cells[i];
    z->state = FIC_LAZY_CLEARED;
    if (z->h.nptr == 0) fic_lz_cells[i] = NULL;
    else { fic_lz_cells[i] = z->slot.p; z->h.nptr = 0; }
    z->slot = fic_w_p(NULL);
  }
  for (i = 0; i < fic_lz_cells_n; i++) if (fic_lz_cells[i] != NULL) FIC_RC_DROP((fic_ref)fic_lz_cells[i]);
  free(fic_lz_seen); free(fic_lz_stack); free(fic_lz_cells);
  fic_lz_seen = fic_lz_stack = fic_lz_cells = NULL;
  fic_lz_seen_cap = fic_lz_seen_n = fic_lz_stack_n = fic_lz_stack_cap = fic_lz_cells_n = fic_lz_cells_cap = 0;
}
#endif

#endif
