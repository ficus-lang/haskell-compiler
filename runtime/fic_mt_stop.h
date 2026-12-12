/* fic_mt_stop.h -- T1c-3 (docs/notes/T1C-3-REVIEW.md M2): the stop of the workers of an MT program. Not a header of its own: fic_conc.h
 * includes it after fic_mt_work.h when FIC_MT is defined.
 *
 * The stop request (any thread; more than once is the same): the stop flag is set, every waiting worker is woken, and a worker that asks
 * wakes the loop thread with a post. A worker stops at its next step boundary (fic_mt_more); the loop thread stops on the exit code
 * (fic_loop_stopped) and tears the program down. Cli.exit (fic_io.h) makes the request from the thread that calls it; the start of the
 * teardown makes it at every end. */
static void fic_mt_stop_request(void) {
  uint32_t i;
  if (fic_mt_nw == 0) return;                                      /* one thread: the loop thread sees the code itself */
  __atomic_store_n(&fic_mt_stop_flag, 1, __ATOMIC_RELEASE);
  for (i = 0; i < fic_mt_nw; i++) { pthread_mutex_lock(&fic_mt_ws[i].mu); pthread_cond_signal(&fic_mt_ws[i].cv); pthread_mutex_unlock(&fic_mt_ws[i].mu); }
  if (fic_mt_self != 0) fic_post(fic_mt_nop, NULL);
}

/* the start of fic_platform_teardown (loop thread): stop and join the workers, free what is left in their inboxes */
static void fic_mt_workers_stop(void) {
  uint32_t i;
  if (fic_mt_nw == 0) return;
  fic_mt_stop_request();
  for (i = 0; i < fic_mt_nw; i++) pthread_join(fic_mt_ws[i].th, NULL);
  FIC_MT_DOM_ALL();
  for (i = 0; i < fic_mt_nw; i++) {
    fic_mt_item *it = fic_mt_ws[i].head;
    while (it != NULL) { fic_mt_item *next = it->next; fic_mt_item_drop(it); it = next; }
    pthread_mutex_destroy(&fic_mt_ws[i].mu); pthread_cond_destroy(&fic_mt_ws[i].cv);
  }
  fic_mt_proxies_free();
  free(fic_mt_ws); fic_mt_ws = NULL; fic_mt_nw = 0;
}
