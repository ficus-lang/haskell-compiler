/* fmn_lazy.h -- Firmiana LAZY-1a: the memoized cell of the `Lazy` module (overlay/Lazy.elm; docs/LAZY-DESIGN.md; Firmiana.Mono.Lazy).
 * Emitted after fmn_closure.h only by programs that call one of its kernels. The JavaScript twin is runtime/fmn_lazy.js.
 *
 * The cell: { header, slot, state }. The slot is one word of the closure ABI right after the header, so the generic walks of
 * fmn_rt.h (release, the FMN_DROP_ALL check) see it through `nptr`, which says whether the slot holds a reference now:
 *   THUNK    the slot is the closure `() -> a`                              nptr 1
 *   FORCING  the closure is being called; the slot is empty                  nptr 0
 *   VALUE    the slot is the value (a struct is boxed, FMN_TAG_BOX)          nptr 1 when the value is a reference, else 0
 *   CLEARED  test builds only (fmn_lazy_sever): the value was taken out      nptr 0
 * Forcing a cell in FORCING is the reentrancy crash. A cell is never matched, reused or written in place by the compiler; the only
 * write is the force, which no holder can observe except through lazyValue, whose result is owned. One thread (T1-D12 ST mode):
 * the multi-threaded force (a CAS on the state) is part of T1c. */
#ifndef FMN_LAZY_H
#define FMN_LAZY_H

#define FMN_TAG_LAZY 0xFFF2u
#ifndef FMN_MT
#else
FMN_STATIC_ASSERT(FMN_TAG_LAZY == FMN_MT_TAG_LAZY, lazy_tag_mt);   /* the sticky walk knows the tag (fmn_mt_cross.h) */
#endif

enum { FMN_LAZY_THUNK, FMN_LAZY_FORCING, FMN_LAZY_VALUE, FMN_LAZY_CLEARED };

typedef struct fmn_lazy { fmn_hdr h; fmn_word slot; uint32_t state; uint32_t spare; } fmn_lazy;
FMN_STATIC_ASSERT(offsetof(fmn_lazy, slot) == 8, lazy_slot);

#define FMN_LAZY_CRASH_TEXT "Lazy.lazyValue: the value was needed while it was being computed (its thunk forces itself)"

static void fmn_lazy_crash(void) {
  fputs(FMN_LAZY_CRASH_TEXT "\n", stderr);
  FMN_CRASHING();
  exit(1);
}

/* makeLazy: consumes the closure */
static FMN_UNUSED fmn_ref fmn_lazy_make(fmn_ref thunk) {
  fmn_lazy *z = (fmn_lazy *)fmn_alloc(sizeof(fmn_lazy), (uint16_t)FMN_TAG_LAZY, 1);
  z->slot = fmn_w_p(thunk);
  z->state = FMN_LAZY_THUNK; z->spare = 0;
  return &z->h;
}

#ifndef FMN_MT
/* lazyValue: borrows the cell; the result is owned (a reference gets a count of its own). `isref`: the value is a reference at this
   key (a struct is boxed by the caller's class, as a closure word) */
static FMN_UNUSED fmn_word fmn_lazy_value(fmn_ref c, int isref) {
  fmn_lazy *z = (fmn_lazy *)c;
  fmn_word v;
  if (z->state == FMN_LAZY_VALUE) {
    v = z->slot;
    if (isref) FMN_RC_DUP(v.p);
    return v;
  }
  if (z->state != FMN_LAZY_THUNK) fmn_lazy_crash();
  {
    fmn_ref f = z->slot.p;
    z->state = FMN_LAZY_FORCING; z->h.nptr = 0; z->slot = fmn_w_p(NULL);
    v = fmn_ap1_own(f, 0u, fmn_w_b(0));          /* the thunk's call consumes it: the cell held its only count */
    z->slot = v; z->h.nptr = isref ? 1 : 0; z->state = FMN_LAZY_VALUE;
    if (isref) FMN_RC_DUP(v.p);
    return v;
  }
}
#else
#include "fmn_mt_lazy.h"
#endif

#if defined(FMN_DROP_ALL) || defined(FMN_STATS)
/* Test builds drop the globals at the end. A global may reach its own cell through the value of that cell (`x = makeLazy (\() -> T x)`:
   Elm accepts the self reference of a top-level value under a lambda), a cycle the counts cannot free. Before the globals are dropped,
   every VALUE cell reachable from them is cleared: the walk first collects the cells (a visited set), then sets them all CLEARED, and
   only then drops the values taken out, so that no freed object is visited. */
static void **fmn_lz_seen, **fmn_lz_stack, **fmn_lz_cells;
static size_t fmn_lz_seen_cap, fmn_lz_seen_n, fmn_lz_stack_n, fmn_lz_stack_cap, fmn_lz_cells_n, fmn_lz_cells_cap;

static void fmn_lz_push(void ***a, size_t *n, size_t *cap, void *p) {
  if (*n == *cap) {
    size_t nc = *cap == 0 ? 256 : *cap * 2;
    void **na = (void **)realloc(*a, nc * sizeof(void *));
    if (na == NULL) fmn_oom();
    *a = na; *cap = nc;
  }
  (*a)[(*n)++] = p;
}

static int fmn_lz_visit(void *p) {                /* 1 when p is new */
  size_t i, m;
  if (fmn_lz_seen_n * 2 >= fmn_lz_seen_cap) {
    size_t oc = fmn_lz_seen_cap, nc = oc == 0 ? 1024 : oc * 2;
    void **old = fmn_lz_seen, **nt = (void **)calloc(nc, sizeof(void *));
    if (nt == NULL) fmn_oom();
    fmn_lz_seen = nt; fmn_lz_seen_cap = nc; fmn_lz_seen_n = 0;
    for (i = 0; i < oc; i++) if (old[i] != NULL) (void)fmn_lz_visit(old[i]);
    free(old);
  }
  m = fmn_lz_seen_cap - 1;
  for (i = ((uintptr_t)p >> 3) * 0x9E3779B1u & m; fmn_lz_seen[i] != NULL; i = (i + 1) & m) if (fmn_lz_seen[i] == p) return 0;
  fmn_lz_seen[i] = p; fmn_lz_seen_n++;
  return 1;
}

static void fmn_lz_kid(void *k) {
#ifndef FMN_MT
  if (k == NULL || ((fmn_hdr *)k)->rc >= FMN_IMMORTAL / 2) return;      /* a static object holds no cell */
#else
  if (k == NULL || FMN_IS_STATIC((fmn_hdr *)k)) return;      /* a static object holds no cell */
#endif
  if (fmn_lz_visit(k)) fmn_lz_push(&fmn_lz_stack, &fmn_lz_stack_n, &fmn_lz_stack_cap, k);
}

/* a root (a reference path of a global) */
static FMN_UNUSED void fmn_lazy_sever_root(fmn_ref r) { fmn_lz_kid(r); }

static FMN_UNUSED void fmn_lazy_sever_run(void) {
  size_t i;
  while (fmn_lz_stack_n > 0) {
    fmn_hdr *o = (fmn_hdr *)fmn_lz_stack[--fmn_lz_stack_n];
    switch (o->tag) {
    case FMN_TAG_VEC_REF: {
      fmn_vec *v = FMN_VEC(o);
      int64_t j;
      for (j = 0; j < v->len; j++) fmn_lz_kid(*(fmn_ref *)(void *)(v->data + (size_t)j * v->esize));
      break; }
    case FMN_TAG_VEC_RAW: case FMN_TAG_STRING:
      break;
    case FMN_TAG_VECTOR: {
      fmn_vector *v = FMN_VECTOR(o);
      const fmn_vdesc *d = v->desc;
      if (d != NULL) {
        unsigned char *e = v->data;
        int64_t j;
        uint32_t k;
        for (j = 0; j < v->len; j++, e += v->esize)
          for (k = 0; k < d->nref; k++) fmn_lz_kid(*(fmn_ref *)(void *)(e + d->off[k]));
      }
      break; }
    case FMN_TAG_PAP: {
      fmn_pap *p = (fmn_pap *)o;
      uint32_t j;
      fmn_lz_kid(p->fun);
      for (j = 0; j < p->nargs; j++) if ((p->mask >> j) & 1u) fmn_lz_kid(p->args[j].p);
      break; }
    default: {
      char *kid = (char *)(o + 1);
      unsigned j, n = o->nptr;
      size_t stride = FMN_KID_STRIDE(o);
      if (o->tag == FMN_TAG_LAZY && ((fmn_lazy *)o)->state == FMN_LAZY_VALUE)
        fmn_lz_push(&fmn_lz_cells, &fmn_lz_cells_n, &fmn_lz_cells_cap, o);
      if (o->tag == FMN_TAG_CLOSURE) kid += sizeof(void *);
      for (j = 0; j < n; j++) fmn_lz_kid(*(fmn_ref *)(void *)(kid + j * stride));
      break; }
    }
  }
  /* clear every collected cell first (a cell freed by the drops below then has no reference left), then drop the values */
  for (i = 0; i < fmn_lz_cells_n; i++) {
    fmn_lazy *z = (fmn_lazy *)fmn_lz_cells[i];
    z->state = FMN_LAZY_CLEARED;
    if (z->h.nptr == 0) fmn_lz_cells[i] = NULL;
    else { fmn_lz_cells[i] = z->slot.p; z->h.nptr = 0; }
    z->slot = fmn_w_p(NULL);
  }
  for (i = 0; i < fmn_lz_cells_n; i++) if (fmn_lz_cells[i] != NULL) FMN_RC_DROP((fmn_ref)fmn_lz_cells[i]);
  free(fmn_lz_seen); free(fmn_lz_stack); free(fmn_lz_cells);
  fmn_lz_seen = fmn_lz_stack = fmn_lz_cells = NULL;
  fmn_lz_seen_cap = fmn_lz_seen_n = fmn_lz_stack_n = fmn_lz_stack_cap = fmn_lz_cells_n = fmn_lz_cells_cap = 0;
}
#endif

#endif
