/* fmn_mt_ustring.h -- T1c-3 (docs/notes/T1C-3-REVIEW.md M3): the one entry cache of fmn_us_at in an MT program (fmn_ustring.h includes it
 * in place of the ST cache). One cache per thread: the workers slice their strings at the same time. The cache's own count makes the
 * count of a cached string 2 or more, so the crossing walk marks it shared and never moves it: a cached string may cross. The cache
 * belongs to the thread, not to a domain: the string it lets go may be another domain's of the same thread, so that drop is not one the
 * owner check of FMN_CHECK compares (FMN_MT_DOM_ANY). A worker gives the count back when it ends (fmn_mt_thread_end). */
static FMN_TLS fmn_ref fmn_us_cs;                 /* the string of the cache, never a view (STR-3) */
static FMN_TLS int64_t fmn_us_ci, fmn_us_cb;      /* an index in UTF-16 units of it and its byte offset, at a character boundary */

static void fmn_us_release(void) {
#ifdef FMN_RC
  if (fmn_us_cs != NULL) { FMN_MT_DOM_PUSH(FMN_MT_DOM_ANY); fmn_drop(fmn_us_cs); fmn_us_cs = NULL; FMN_MT_DOM_POP(); }
#endif
}
static void fmn_us_use(fmn_ref s) {
  if (s != fmn_us_cs) {
#ifdef FMN_RC
    fmn_dup(s);
    fmn_us_release();
    fmn_mt_at_thread_end = fmn_us_release;
#endif
    fmn_us_cs = s; fmn_us_ci = 0; fmn_us_cb = 0;
  }
}
