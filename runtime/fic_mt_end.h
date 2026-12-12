/* fic_mt_end.h -- T1c-1: the end of a thread and of the program, MT runtime (fic_rt.h includes it before fic_shutdown; see
 * fic_mt_base.h). A thread that ran Ficus code and ends (a worker, a test's pthread) calls fic_mt_thread_end: its counters go to the
 * global sums and its drop stack is freed. Its heap stays (other threads may hold its cells), and is given back by fic_mt_pool_release_all
 * at the end of the program. fic_shutdown, on the last thread, collects the sums first. The walk's and the copy's stacks
 * (fic_mt_cross.h) are this thread's too and are freed (T1c-1 review S4). */
/* this thread's drop, walk and copy stacks (they are thread local: a thread that ends without this leaks them) */
static FIC_UNUSED void fic_mt_stacks_free(void) {
  free(fic_dstack); fic_dstack = NULL; fic_dtop = fic_dcap = 0;
  free(fic_xstack); fic_xstack = NULL; fic_xtop = fic_xcap = 0;
  free(fic_cslot); fic_cslot = NULL; fic_ctop = fic_ccap = 0;
}
/* the stacks of the walk and the copy of the thread that shuts the program down (fic_shutdown; the others free theirs at their end) */
static void fic_mt_stacks_release(void) {
  free(fic_xstack); fic_xstack = NULL; fic_xtop = fic_xcap = 0;
  free(fic_cslot); fic_cslot = NULL; fic_ctop = fic_ccap = 0;
}
/* what this thread still holds for itself, given back when it ends, before its counters are folded (the string cache: fic_mt_ustring.h) */
static FIC_TLS void (*fic_mt_at_thread_end)(void);
static FIC_UNUSED void fic_mt_thread_end(void) {
  if (fic_mt_at_thread_end != NULL) fic_mt_at_thread_end();
  fic_mt_stats_fold();
  fic_mt_stacks_free();
}
