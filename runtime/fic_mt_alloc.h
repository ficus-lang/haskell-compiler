/* fic_mt_alloc.h -- T1c-1: fic_alloc of the MT runtime (fic_rt.h includes it in place of the ST fic_alloc; see fic_mt_base.h). The
 * same as the ST one but for the refill of an empty class list, which first takes the cells other threads gave back (fic_pool_refill). */
static inline void *fic_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {
  fic_hdr *h;
  if (nptr > 255) abort();
#ifndef FIC_NO_POOL
  {
    size_t c = (bytes + 7) >> 3;
    if (c < 2) c = 2;
    if (c <= FIC_MAX_CLASS) {
      h = (fic_hdr *)fic_free_list[c];
      if (h != NULL) { fic_free_list[c] = *(void **)h; FIC_UNPOISON((char *)h + 8, c * 8 - 8); }
      else h = (fic_hdr *)fic_pool_refill(c);
      h->cls = (uint8_t)c;
    }
#ifdef FIC_HUGE
    else if (bytes >= FIC_HUGE_MIN) { h = fic_huge_alloc(bytes); if (h == NULL) abort(); }
#endif
    else { h = (fic_hdr *)malloc(bytes); if (h == NULL) abort(); h->cls = 0; }
  }
#else
  {                                   /* no pool (ASan): malloc, but the size class is kept so that a reuse token can be checked (S4) */
    size_t c = (bytes + 7) >> 3;
    if (c < 2) c = 2;
    h = (fic_hdr *)malloc(c * 8);
    if (h == NULL) abort();
    h->cls = c <= FIC_MAX_CLASS ? (uint8_t)c : 0;
  }
#endif
  h->rc = 1; h->tag = tag; h->nptr = (uint8_t)nptr;
  fic_live_objects++; fic_total_allocs++;
#ifdef FIC_STATS
  if (fic_live_objects > fic_peak_live) fic_peak_live = fic_live_objects;
#endif
#ifdef FIC_DROP_ALL
  fic_reg_add(h);
#endif
  FIC_MT_OWN_BORN(h);                 /* T1c-2: FIC_CHECK records the domain that made it (fic_mt_owner.h) */
  return h;
}
