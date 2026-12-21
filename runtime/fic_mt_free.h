/* fic_mt_free.h -- T1c-1: fic_free_obj of the MT runtime (fic_rt.h includes it in place of the ST one; see fic_mt_base.h).
 * A cell of a plain pool class never left the thread that made it: onto this thread's list, no other test (the ST path). Any other
 * class byte (huge, malloc, or FIC_CLS_CROSSED: the cell was moved or shared by a crossing, so another thread's slab may hold it) takes
 * the cold path, which tests the owner of a crossed cell (T1c-m finding 1: the owner test only where a cell may be foreign). */
#ifndef FIC_NO_POOL
/* a dead cell back to the pool (no counter changes): huge blocks unmapped, malloc'd ones freed, a crossed cell to its owner */
static FIC_COLD void fic_pool_put_rare(void *o, unsigned c) {
#ifdef FIC_HUGE
  if (c == FIC_HUGE_CLS) { fic_huge_free(o); return; }
#endif
  if (c == 0) { free(o); return; }
  c &= ~FIC_CLS_CROSSED;
  if (fic_heap_self == NULL || FIC_SLAB_OF(o)->owner != fic_heap_self) { fic_free_remote(o); return; }
  *(void **)o = fic_free_list[c]; fic_free_list[c] = o;
  FIC_POISON((char *)o + 8, (size_t)c * 8 - 8);
}
static inline void fic_pool_put(void *o, unsigned c) {
  if (c - 2u <= FIC_MAX_CLASS - 2u) {
    *(void **)o = fic_free_list[c]; fic_free_list[c] = o;
    FIC_POISON((char *)o + 8, (size_t)c * 8 - 8);
  } else fic_pool_put_rare(o, c);
}
#endif

/* free an object whose count is zero or that was moved out (a reuse token not reused) */
static inline FIC_ALWAYS_INLINE void fic_free_obj(void *o) {
#ifdef FIC_COUNTING
  fic_live_objects--;
#endif
#ifdef FIC_DROP_ALL
  fic_reg_del(o);
#endif
  FIC_MT_OWN_DEAD(o);                 /* T1c-2 (FIC_CHECK) */
#ifndef FIC_NO_POOL
  fic_pool_put(o, ((fic_hdr *)o)->cls);
#else
  free(o);
#endif
}
