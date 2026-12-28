/* fmn_mt_alloc.h -- T1c-1: fmn_alloc of the MT runtime (fmn_rt.h includes it in place of the ST fmn_alloc; see fmn_mt_base.h). The
 * same as the ST one but for the refill of an empty class list, which first takes the cells other threads gave back (fmn_pool_refill). */
static inline FMN_ALWAYS_INLINE void *fmn_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {
  fmn_hdr *h;
  if (nptr > 255) abort();
#ifndef FMN_NO_POOL
  {
    size_t c = (bytes + 7) >> 3;
    if (c < 2) c = 2;
    if (c <= FMN_MAX_CLASS) {
      h = (fmn_hdr *)fmn_free_list[c];
      if (h != NULL) { fmn_free_list[c] = *(void **)h; FMN_UNPOISON((char *)h + 8, c * 8 - 8); }
      else h = (fmn_hdr *)fmn_pool_refill(c);
      h->cls = (uint8_t)c;
    }
    else h = (fmn_hdr *)fmn_alloc_large(bytes);
  }
#else
  {                                   /* no pool (ASan): malloc, but the size class is kept so that a reuse token can be checked (S4) */
    size_t c = (bytes + 7) >> 3;
    if (c < 2) c = 2;
    h = (fmn_hdr *)malloc(c * 8);
    if (h == NULL) fmn_oom();
    h->cls = c <= FMN_MAX_CLASS ? (uint8_t)c : 0;
  }
#endif
  h->rc = 1; h->tag = tag; h->nptr = (uint8_t)nptr;
#ifdef FMN_COUNTING
  fmn_live_objects++; fmn_total_allocs++;
#endif
#ifdef FMN_STATS
  if (fmn_live_objects > fmn_peak_live) fmn_peak_live = fmn_live_objects;
#endif
#ifdef FMN_DROP_ALL
  fmn_reg_add(h);
#endif
  FMN_MT_OWN_BORN(h);                 /* T1c-2: FMN_CHECK records the domain that made it (fmn_mt_owner.h) */
  return h;
}
