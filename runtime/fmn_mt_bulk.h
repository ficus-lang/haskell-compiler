/* fmn_mt_bulk.h -- AL-2 (docs/notes/AL-2.md): the rest of a large drop walk, MT runtime. Not a header of its own: fmn_rt.h includes it after
 * fmn_mt_drop.h when FMN_MT is defined. fmn_free_large (fmn_mt_hist.h) goes on here with the object the walk is at and the bottom of
 * its part of the drop stack; the releases are those of its general case, in the same order. What differs is where a dead cell goes:
 *   - a cell of a slab of this thread, crossed or not: marked in its page's bitmap (fmn_mt_slab.h);
 *   - any other: the path of fmn_mt_free.h, unchanged. A crossed cell of another thread's slab goes on its owner's remote list, and the
 *     owner marks it when it drains the list; one that never crossed (this thread drops what an ended worker left) goes on this
 *     thread's class list; huge and malloc'd blocks go back to the system.
 * So the owner is tested for EVERY cell here, not only for FMN_CLS_CROSSED ones: a mark in another heap's slab would be a data race. */
#ifdef FMN_BITMAP_POOL
static inline FMN_ALWAYS_INLINE void fmn_free_bulk_obj(fmn_ref o, const fmn_heap *self) {
  unsigned c = o->cls, k = c & ~FMN_CLS_CROSSED;
#ifdef FMN_COUNTING
  fmn_live_objects--;
#endif
#ifdef FMN_DROP_ALL
  fmn_reg_del(o);
#endif
  FMN_MT_OWN_DEAD(o);
  if (k - 2u <= FMN_MAX_CLASS - 2u && FMN_SLAB_OF(o)->owner == self) fmn_pool_mark(o, k);
  else fmn_pool_put(o, c);
}

#define FMN_BULK_CHILD(kexpr) do { \
    fmn_ref k_ = (kexpr); \
    uint32_t r_ = FMN_RC_READ(k_); \
    if (FMN_MT_RELEASES(k_, r_)) { \
      if (fmn_is_leaf(k_)) fmn_free_bulk_obj(k_, self); \
      else { if (next != NULL) fmn_dpush(next); next = k_; } \
    } \
  } while (0)

static FMN_NOINLINE void fmn_free_bulk(fmn_ref o, size_t base) {
  const fmn_heap *self = fmn_heap_self;            /* the walk allocates nothing, so this stays */
  for (;;) {
    fmn_ref next = NULL;
    if (o->tag < 0xFFC0u && o->nptr - 1u <= 1u) {          /* a plain cell with one or two references, as in fmn_free_slow */
      FMN_BULK_CHILD(((fmn_ref *)(void *)(o + 1))[0]);
      if (o->nptr == 2) FMN_BULK_CHILD(((fmn_ref *)(void *)(o + 1))[1]);
    } else
    switch (o->tag) {
    case FMN_TAG_VEC_REF: {
      fmn_vec *v = FMN_VEC(o);
      int64_t i;
      for (i = 0; i < v->len; i++) FMN_BULK_CHILD(*(fmn_ref *)(void *)(v->data + (size_t)i * v->esize));
      break; }
    case FMN_TAG_VEC_RAW:
      break;
    case FMN_TAG_STRING:
      if (o->nptr != 0) FMN_BULK_CHILD(FMN_STRVIEW(o)->parent);
      break;
    case FMN_TAG_VECTOR: {
      fmn_vector *v = FMN_VECTOR(o);
      const fmn_vdesc *d = v->desc;
      if (d != NULL) {
        unsigned char *e = v->data;
        int64_t i;
        uint32_t k;
        for (i = 0; i < v->len; i++, e += v->esize)
          for (k = 0; k < d->nref; k++) FMN_BULK_CHILD(*(fmn_ref *)(void *)(e + d->off[k]));
      }
      break; }
    case FMN_TAG_PAP: {
      fmn_pap *p = (fmn_pap *)o;
      uint32_t i;
      FMN_BULK_CHILD(p->fun);
      for (i = 0; i < p->nargs; i++) if ((p->mask >> i) & 1u) FMN_BULK_CHILD(p->args[i].p);
      break; }
    default: {
      char *kid = (char *)(o + 1);
      unsigned i, n = o->nptr;
      size_t stride = FMN_KID_STRIDE(o);
      if (o->tag == FMN_TAG_CLOSURE) kid += sizeof(void *);                              /* skip the code pointer */
      for (i = 0; i < n; i++) FMN_BULK_CHILD(*(fmn_ref *)(void *)(kid + i * stride));
      break; }
    }
    fmn_free_bulk_obj(o, self);
    if (next != NULL) { o = next; continue; }
    if (fmn_dtop > base) o = fmn_dstack[--fmn_dtop];
    else break;
  }
}
#endif
