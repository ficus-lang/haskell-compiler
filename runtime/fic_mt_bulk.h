/* fic_mt_bulk.h -- AL-2 (docs/notes/AL-2.md): the rest of a large drop walk, MT runtime. Not a header of its own: fic_rt.h includes it after
 * fic_mt_drop.h when FIC_MT is defined. fic_free_slow goes on here after FIC_BULK_N objects, with the object it is at and the bottom of
 * its part of the drop stack; the releases are those of its general case, in the same order. What differs is where a dead cell goes:
 *   - a cell of a slab of this thread, crossed or not: marked in its page's bitmap (fic_mt_slab.h);
 *   - any other: the path of fic_mt_free.h, unchanged. A crossed cell of another thread's slab goes on its owner's remote list, and the
 *     owner marks it when it drains the list; one that never crossed (this thread drops what an ended worker left) goes on this
 *     thread's class list; huge and malloc'd blocks go back to the system.
 * So the owner is tested for EVERY cell here, not only for FIC_CLS_CROSSED ones: a mark in another heap's slab would be a data race. */
#ifdef FIC_BITMAP_POOL
static inline FIC_ALWAYS_INLINE void fic_free_bulk_obj(fic_ref o, const fic_heap *self) {
  unsigned c = o->cls, k = c & ~FIC_CLS_CROSSED;
#ifdef FIC_COUNTING
  fic_live_objects--;
#endif
#ifdef FIC_DROP_ALL
  fic_reg_del(o);
#endif
  FIC_MT_OWN_DEAD(o);
  if (k - 2u <= FIC_MAX_CLASS - 2u && FIC_SLAB_OF(o)->owner == self) fic_pool_mark(o, k);
  else fic_pool_put(o, c);
}

#define FIC_BULK_CHILD(kexpr) do { \
    fic_ref k_ = (kexpr); \
    uint32_t r_ = FIC_RC_READ(k_); \
    if (FIC_MT_RELEASES(k_, r_)) { \
      if (fic_is_leaf(k_)) fic_free_bulk_obj(k_, self); \
      else { if (next != NULL) fic_dpush(next); next = k_; } \
    } \
  } while (0)

static FIC_NOINLINE void fic_free_bulk(fic_ref o, size_t base) {
  const fic_heap *self = fic_heap_self;            /* the walk allocates nothing, so this stays */
  for (;;) {
    fic_ref next = NULL;
    if (o->tag < 0xFFC0u && o->nptr - 1u <= 1u) {          /* a plain cell with one or two references, as in fic_free_slow */
      FIC_BULK_CHILD(((fic_ref *)(void *)(o + 1))[0]);
      if (o->nptr == 2) FIC_BULK_CHILD(((fic_ref *)(void *)(o + 1))[1]);
    } else
    switch (o->tag) {
    case FIC_TAG_VEC_REF: {
      fic_vec *v = FIC_VEC(o);
      int64_t i;
      for (i = 0; i < v->len; i++) FIC_BULK_CHILD(*(fic_ref *)(void *)(v->data + (size_t)i * v->esize));
      break; }
    case FIC_TAG_VEC_RAW:
      break;
    case FIC_TAG_STRING:
      if (o->nptr != 0) FIC_BULK_CHILD(FIC_STRVIEW(o)->parent);
      break;
    case FIC_TAG_VECTOR: {
      fic_vector *v = FIC_VECTOR(o);
      const fic_vdesc *d = v->desc;
      if (d != NULL) {
        unsigned char *e = v->data;
        int64_t i;
        uint32_t k;
        for (i = 0; i < v->len; i++, e += v->esize)
          for (k = 0; k < d->nref; k++) FIC_BULK_CHILD(*(fic_ref *)(void *)(e + d->off[k]));
      }
      break; }
    case FIC_TAG_PAP: {
      fic_pap *p = (fic_pap *)o;
      uint32_t i;
      FIC_BULK_CHILD(p->fun);
      for (i = 0; i < p->nargs; i++) if ((p->mask >> i) & 1u) FIC_BULK_CHILD(p->args[i].p);
      break; }
    default: {
      char *kid = (char *)(o + 1);
      unsigned i, n = o->nptr;
      size_t stride = FIC_KID_STRIDE(o);
      if (o->tag == FIC_TAG_CLOSURE) kid += sizeof(void *);                              /* skip the code pointer */
      for (i = 0; i < n; i++) FIC_BULK_CHILD(*(fic_ref *)(void *)(kid + i * stride));
      break; }
    }
    fic_free_bulk_obj(o, self);
    if (next != NULL) { o = next; continue; }
    if (fic_dtop > base) o = fic_dstack[--fic_dtop];
    else break;
  }
}
#endif
