/* fmn_mt_free.h -- T1c-1: fmn_free_obj of the MT runtime (fmn_rt.h includes it in place of the ST one; see fmn_mt_base.h).
 * A cell of a plain pool class never left the thread that made it: onto this thread's list, no other test (the ST path). Any other
 * class byte (huge, malloc, or FMN_CLS_CROSSED: the cell was moved or shared by a crossing, so another thread's slab may hold it) takes
 * the cold path, which tests the owner of a crossed cell (T1c-m finding 1: the owner test only where a cell may be foreign). */
#ifndef FMN_NO_POOL
/* a dead cell back to the pool (no counter changes): huge blocks unmapped, malloc'd ones freed, a crossed cell to its owner */
static FMN_COLD void fmn_pool_put_rare(void *o, unsigned c) {
#ifdef FMN_HUGE
  if (c == FMN_HUGE_CLS) { fmn_huge_free(o); return; }
#endif
  if (c == 0) { free(o); return; }
  c &= ~FMN_CLS_CROSSED;
  if (fmn_heap_self == NULL || FMN_SLAB_OF(o)->owner != fmn_heap_self) { fmn_free_remote(o); return; }
  *(void **)o = fmn_free_list[c]; fmn_free_list[c] = o;
  FMN_POISON((char *)o + 8, (size_t)c * 8 - 8);
}
static inline void fmn_pool_put(void *o, unsigned c) {
  if (c - 2u <= FMN_MAX_CLASS - 2u) {
    *(void **)o = fmn_free_list[c]; fmn_free_list[c] = o;
    FMN_POISON((char *)o + 8, (size_t)c * 8 - 8);
  } else fmn_pool_put_rare(o, c);
}
#endif

/* free an object whose count is zero or that was moved out (a reuse token not reused) */
static inline FMN_ALWAYS_INLINE void fmn_free_obj(void *o) {
#ifdef FMN_COUNTING
  fmn_live_objects--;
#endif
#ifdef FMN_DROP_ALL
  fmn_reg_del(o);
#endif
  FMN_MT_OWN_DEAD(o);                 /* T1c-2 (FMN_CHECK) */
#ifndef FMN_NO_POOL
  fmn_pool_put(o, ((fmn_hdr *)o)->cls);
#else
  free(o);
#endif
}
