/* fmn_mt_end.h -- T1c-1: the end of a thread and of the program, MT runtime (fmn_rt.h includes it before fmn_shutdown; see
 * fmn_mt_base.h). A thread that ran Firmiana code and ends (a worker, a test's pthread) calls fmn_mt_thread_end: its counters go to the
 * global sums and its drop stack is freed. Its heap stays (other threads may hold its cells), and is given back by fmn_mt_pool_release_all
 * at the end of the program. fmn_shutdown, on the last thread, collects the sums first. The walk's and the copy's stacks
 * (fmn_mt_cross.h) are this thread's too and are freed (T1c-1 review S4). */
/* this thread's drop, walk and copy stacks (they are thread local: a thread that ends without this leaks them) */
static FMN_UNUSED void fmn_mt_stacks_free(void) {
  free(fmn_dstack); fmn_dstack = NULL; fmn_dtop = fmn_dcap = 0;
  free(fmn_xstack); fmn_xstack = NULL; fmn_xtop = fmn_xcap = 0;
  free(fmn_cslot); fmn_cslot = NULL; fmn_ctop = fmn_ccap = 0;
}
/* the stacks of the walk and the copy of the thread that shuts the program down (fmn_shutdown; the others free theirs at their end) */
static void fmn_mt_stacks_release(void) {
  free(fmn_xstack); fmn_xstack = NULL; fmn_xtop = fmn_xcap = 0;
  free(fmn_cslot); fmn_cslot = NULL; fmn_ctop = fmn_ccap = 0;
}
/* what this thread still holds for itself, given back when it ends, before its counters are folded (the string cache: fmn_mt_ustring.h) */
static FMN_TLS void (*fmn_mt_at_thread_end)(void);
static FMN_UNUSED void fmn_mt_thread_end(void) {
  if (fmn_mt_at_thread_end != NULL) fmn_mt_at_thread_end();
  fmn_mt_stats_fold();
  fmn_mt_stacks_free();
}
