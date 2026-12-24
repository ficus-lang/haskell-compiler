/* fic_mt_drop.h -- T1c-1: the release of the children in the generic drop, MT runtime (fic_rt.h includes it in place of the ST
 * FIC_RELEASE_CHILD and fic_free_slow; see fic_mt_base.h). The same walk and order as the ST drop, PERF-free's chain fast path included,
 * with the signed test of fic_drop on each child: plain when local, an atomic decrement when shared, nothing when sticky. The flagged
 * release stays inline (out of line it cost bintree 12%, T1c-m). A cell that dies here and crossed goes to its owner (fic_free_obj). */
/* a flagged child loses one count; 1 when that was the last (sticky objects never die) */
static int fic_release_flagged(fic_ref k) {
  if ((FIC_RC_READ(k) & FIC_STICKY) != 0) return 0;
  return __atomic_sub_fetch(&k->rc, 1u, __ATOMIC_ACQ_REL) == FIC_SHARED;
}
/* the release of one child whose count was read as r_: 1 when it died */
#define FIC_MT_RELEASES(k_, r_) ((int32_t)(r_) > 1 ? ((k_)->rc = (r_) - 1, 0) : (r_) == 1 ? 1 : fic_release_flagged(k_))

#define FIC_RELEASE_CHILD(kexpr) do { \
    fic_ref k_ = (kexpr); \
    uint32_t r_ = FIC_RC_READ(k_); \
    if (FIC_MT_RELEASES(k_, r_)) { \
      if (fic_is_leaf(k_)) fic_free_obj(k_); \
      else { if (next != NULL) fic_dpush(next); next = k_; } \
    } \
  } while (0)

#ifdef FIC_BITMAP_POOL
static FIC_NOINLINE void fic_free_large(fic_ref o, size_t base);     /* AL-1b: fic_mt_hist.h */
#endif
/* the walk from the dead object o, as in fic_rt.h */
#define FIC_FREE_WALK(STEP) \
  for (;;) { \
    fic_ref next = NULL;                           /* continue with the last child that dies */ \
    STEP; \
    /* PERF-free's chain fast path, with the flag test of the child */ \
    if (o->tag < 0xFFC0u && o->nptr == 1) { \
      fic_ref k = *(fic_ref *)(void *)(o + 1); \
      uint32_t r = FIC_RC_READ(k); \
      if (FIC_MT_RELEASES(k, r)) { \
        if (!fic_is_leaf(k)) { fic_free_obj(o); o = k; continue; } \
        fic_free_obj(k); \
      } \
      fic_free_obj(o); \
      goto pop; \
    } \
    if (o->tag < 0xFFC0u && o->nptr == 2) { \
      FIC_RELEASE_CHILD(((fic_ref *)(void *)(o + 1))[0]); \
      FIC_RELEASE_CHILD(((fic_ref *)(void *)(o + 1))[1]); \
    } else \
    switch (o->tag) { \
    case FIC_TAG_VEC_REF: { \
      fic_vec *v = FIC_VEC(o); \
      int64_t i; \
      for (i = 0; i < v->len; i++) FIC_RELEASE_CHILD(*(fic_ref *)(void *)(v->data + (size_t)i * v->esize)); \
      break; } \
    case FIC_TAG_VEC_RAW: \
      break; \
    case FIC_TAG_STRING:                           /* a view: its parent (STR-3) */ \
      if (o->nptr != 0) FIC_RELEASE_CHILD(FIC_STRVIEW(o)->parent); \
      break; \
    case FIC_TAG_VECTOR: { \
      fic_vector *v = FIC_VECTOR(o); \
      const fic_vdesc *d = v->desc; \
      if (d != NULL) { \
        unsigned char *e = v->data; \
        int64_t i; \
        uint32_t k; \
        for (i = 0; i < v->len; i++, e += v->esize) \
          for (k = 0; k < d->nref; k++) FIC_RELEASE_CHILD(*(fic_ref *)(void *)(e + d->off[k])); \
      } \
      break; } \
    case FIC_TAG_PAP: { \
      fic_pap *p = (fic_pap *)o; \
      uint32_t i; \
      FIC_RELEASE_CHILD(p->fun); \
      for (i = 0; i < p->nargs; i++) if ((p->mask >> i) & 1u) FIC_RELEASE_CHILD(p->args[i].p); \
      break; } \
    default: { \
      char *kid = (char *)(o + 1); \
      unsigned i, n = o->nptr; \
      size_t stride = FIC_KID_STRIDE(o); \
      if (o->tag == FIC_TAG_CLOSURE) kid += sizeof(void *); \
      for (i = 0; i < n; i++) FIC_RELEASE_CHILD(*(fic_ref *)(void *)(kid + i * stride)); \
      break; } \
    } \
    fic_free_obj(o); \
    if (next != NULL) { o = next; continue; } \
  pop: \
    if (fic_dtop > base) o = fic_dstack[--fic_dtop]; \
    else break; \
  }
#ifdef FIC_BITMAP_POOL
static FIC_TLS int fic_walk_hist;                       /* AL-1b: the thread's history of its large walks, see fic_mt_hist.h */
static inline int fic_walk_turn(void);
static FIC_NOINLINE void fic_free_plain(fic_ref o, size_t base) { FIC_FREE_WALK((void)0) }
static FIC_NOINLINE void fic_free_counted(fic_ref o) {
  size_t base = fic_dtop, left = FIC_BULK_N;
  FIC_FREE_WALK(if (left-- == 0) { fic_free_large(o, base); return; })
}
static void fic_free_slow(fic_ref o) {            /* o has just lost its last count */
  FIC_STAT(fic_n_free_slow++);
  if (fic_walk_hist != 0 && fic_walk_turn()) fic_free_plain(o, fic_dtop);
  else fic_free_counted(o);
}
#else
static void fic_free_slow(fic_ref o) {            /* o has just lost its last count */
  size_t base = fic_dtop;
  FIC_STAT(fic_n_free_slow++);
  FIC_FREE_WALK((void)0)
}
#endif

/* a flagged object loses one count (sticky: nothing); the last one frees it */
static void fic_drop_flagged(fic_ref p) {
  if (fic_release_flagged(p)) fic_free_slow(p);
}
