/* fic_mt_ustring.h -- T1c-3 (docs/notes/T1C-3-REVIEW.md M3): the one entry cache of fic_us_at in an MT program (fic_ustring.h includes it
 * in place of the ST cache). One cache per thread: the workers slice their strings at the same time. The cache's own count makes the
 * count of a cached string 2 or more, so the crossing walk marks it shared and never moves it: a cached string may cross. The cache
 * belongs to the thread, not to a domain: the string it lets go may be another domain's of the same thread, so that drop is not one the
 * owner check of FIC_CHECK compares (FIC_MT_DOM_ANY). A worker gives the count back when it ends (fic_mt_thread_end). */
static FIC_TLS fic_ref fic_us_cs;                 /* the string of the cache, never a view (STR-3) */
static FIC_TLS int64_t fic_us_ci, fic_us_cb;      /* an index in UTF-16 units of it and its byte offset, at a character boundary */

static void fic_us_release(void) {
#ifdef FIC_RC
  if (fic_us_cs != NULL) { FIC_MT_DOM_PUSH(FIC_MT_DOM_ANY); fic_drop(fic_us_cs); fic_us_cs = NULL; FIC_MT_DOM_POP(); }
#endif
}
static void fic_us_use(fic_ref s) {
  if (s != fic_us_cs) {
#ifdef FIC_RC
    fic_dup(s);
    fic_us_release();
    fic_mt_at_thread_end = fic_us_release;
#endif
    fic_us_cs = s; fic_us_ci = 0; fic_us_cb = 0;
  }
}
