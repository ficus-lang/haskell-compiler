/* fic_mt_end.h -- T1c-1: the end of a thread and of the program, MT runtime (fic_rt.h includes it before fic_shutdown; see
 * fic_mt_base.h). A thread that ran Ficus code and ends (a worker, a test's pthread) calls fic_mt_thread_end: its counters go to the
 * global sums and its drop stack is freed. Its heap stays (other threads may hold its cells), and is given back by fic_mt_pool_release_all
 * at the end of the program. fic_shutdown, on the last thread, collects the sums first. */
static void fic_mt_thread_end(void) {
  fic_mt_stats_fold();
  free(fic_dstack); fic_dstack = NULL; fic_dtop = fic_dcap = 0;
}
