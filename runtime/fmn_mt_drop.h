/* fmn_mt_drop.h -- T1c-1: the release of the children in the generic drop, MT runtime (fmn_rt.h includes it in place of the ST
 * FMN_RELEASE_CHILD and fmn_free_slow; see fmn_mt_base.h). The same walk and order as the ST drop, PERF-free's chain fast path included,
 * with the signed test of fmn_drop on each child: plain when local, an atomic decrement when shared, nothing when sticky. The flagged
 * release stays inline (out of line it cost bintree 12%, T1c-m). A cell that dies here and crossed goes to its owner (fmn_free_obj). */
/* a flagged child loses one count; 1 when that was the last (sticky objects never die) */
static int fmn_release_flagged(fmn_ref k) {
  if ((FMN_RC_READ(k) & FMN_STICKY) != 0) return 0;
  return __atomic_sub_fetch(&k->rc, 1u, __ATOMIC_ACQ_REL) == FMN_SHARED;
}
/* the release of one child whose count was read as r_: 1 when it died */
#define FMN_MT_RELEASES(k_, r_) ((int32_t)(r_) > 1 ? ((k_)->rc = (r_) - 1, 0) : (r_) == 1 ? 1 : fmn_release_flagged(k_))

#define FMN_RELEASE_CHILD(kexpr) do { \
    fmn_ref k_ = (kexpr); \
    uint32_t r_ = FMN_RC_READ(k_); \
    if (FMN_MT_RELEASES(k_, r_)) { \
      if (fmn_is_leaf(k_)) fmn_free_obj(k_); \
      else { if (next != NULL) fmn_dpush(next); next = k_; } \
    } \
  } while (0)

#ifdef FMN_BITMAP_POOL
static FMN_NOINLINE void fmn_free_large(fmn_ref o, size_t base);     /* AL-1b: fmn_mt_hist.h */
#endif
/* the walk from the dead object o, as in fmn_rt.h */
#define FMN_FREE_WALK(STEP) \
  for (;;) { \
    fmn_ref next = NULL;                           /* continue with the last child that dies */ \
    STEP; \
    /* PERF-free's chain fast path, with the flag test of the child */ \
    if (o->tag < 0xFFC0u && o->nptr == 1) { \
      fmn_ref k = *(fmn_ref *)(void *)(o + 1); \
      uint32_t r = FMN_RC_READ(k); \
      if (FMN_MT_RELEASES(k, r)) { \
        if (!fmn_is_leaf(k)) { fmn_free_obj(o); o = k; continue; } \
        fmn_free_obj(k); \
      } \
      fmn_free_obj(o); \
      goto pop; \
    } \
    if (o->tag < 0xFFC0u && o->nptr == 2) { \
      FMN_RELEASE_CHILD(((fmn_ref *)(void *)(o + 1))[0]); \
      FMN_RELEASE_CHILD(((fmn_ref *)(void *)(o + 1))[1]); \
    } else \
    switch (o->tag) { \
    case FMN_TAG_VEC_REF: { \
      fmn_vec *v = FMN_VEC(o); \
      int64_t i; \
      for (i = 0; i < v->len; i++) FMN_RELEASE_CHILD(*(fmn_ref *)(void *)(v->data + (size_t)i * v->esize)); \
      break; } \
    case FMN_TAG_VEC_RAW: \
      break; \
    case FMN_TAG_STRING:                           /* a view: its parent (STR-3) */ \
      if (o->nptr != 0) FMN_RELEASE_CHILD(FMN_STRVIEW(o)->parent); \
      break; \
    case FMN_TAG_VECTOR: { \
      fmn_vector *v = FMN_VECTOR(o); \
      const fmn_vdesc *d = v->desc; \
      if (d != NULL) { \
        unsigned char *e = v->data; \
        int64_t i; \
        uint32_t k; \
        for (i = 0; i < v->len; i++, e += v->esize) \
          for (k = 0; k < d->nref; k++) FMN_RELEASE_CHILD(*(fmn_ref *)(void *)(e + d->off[k])); \
      } \
      break; } \
    case FMN_TAG_PAP: { \
      fmn_pap *p = (fmn_pap *)o; \
      uint32_t i; \
      FMN_RELEASE_CHILD(p->fun); \
      for (i = 0; i < p->nargs; i++) if ((p->mask >> i) & 1u) FMN_RELEASE_CHILD(p->args[i].p); \
      break; } \
    default: { \
      char *kid = (char *)(o + 1); \
      unsigned i, n = o->nptr; \
      size_t stride = FMN_KID_STRIDE(o); \
      if (o->tag == FMN_TAG_CLOSURE) kid += sizeof(void *); \
      for (i = 0; i < n; i++) FMN_RELEASE_CHILD(*(fmn_ref *)(void *)(kid + i * stride)); \
      break; } \
    } \
    fmn_free_obj(o); \
    if (next != NULL) { o = next; continue; } \
  pop: \
    if (fmn_dtop > base) o = fmn_dstack[--fmn_dtop]; \
    else break; \
  }
#ifdef FMN_BITMAP_POOL
static FMN_TLS int fmn_walk_hist;                       /* AL-1b: the thread's history of its large walks, see fmn_mt_hist.h */
static FMN_TLS int32_t fmn_walk_left = 1;               /* AL-3: as in fmn_rt.h */
static FMN_NOINLINE void fmn_free_turn(fmn_ref o);
static FMN_NOINLINE void fmn_free_plain(fmn_ref o, size_t base) { FMN_FREE_WALK((void)0) }
static FMN_NOINLINE void fmn_free_counted(fmn_ref o) {
  size_t base = fmn_dtop, left = FMN_BULK_N;
  FMN_FREE_WALK(if (left-- == 0) { fmn_free_large(o, base); return; })
}
static void fmn_free_slow(fmn_ref o) {            /* o has just lost its last count */
  FMN_STAT(fmn_n_free_slow++);
  if (--fmn_walk_left == 0) fmn_free_turn(o); else fmn_free_counted(o);
}
#else
static void fmn_free_slow(fmn_ref o) {            /* o has just lost its last count */
  size_t base = fmn_dtop;
  FMN_STAT(fmn_n_free_slow++);
  FMN_FREE_WALK((void)0)
}
#endif

/* a flagged object loses one count (sticky: nothing); the last one frees it */
static void fmn_drop_flagged(fmn_ref p) {
  if (fmn_release_flagged(p)) fmn_free_slow(p);
}
