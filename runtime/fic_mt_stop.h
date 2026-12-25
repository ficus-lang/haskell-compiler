/* fic_mt_stop.h -- T1c-3 (docs/notes/T1C-3-REVIEW.md M2, S1, S3, S4): the stop of the workers of an MT program and its end beside them. Not a
 * header of its own: fic_conc.h includes it after fic_mt_work.h when FIC_MT is defined.
 *
 * The stop request (any thread; more than once is the same): the stop flag is set, every waiting worker is woken, and a worker that asks
 * wakes the loop thread with a post. A worker stops at its next step boundary (fic_mt_more); the loop thread stops on the exit code
 * (fic_loop_stopped) and tears the program down. Cli.exit (fic_io.h) makes the request from the thread that calls it; the start of the
 * teardown makes it at every end.
 *
 * The end with a worker inside a long step. A step is never interrupted, so the teardown waits FIC_MT_STOP_MS for the workers to leave;
 * if one has not, the program ends at once (fic_mt_finish) without the teardown, which only gives memory back. What does not happen then:
 * the cancel functions of pending extern tasks and the library's atexit functions. Test builds (FIC_STATS, FIC_DROP_ALL, FIC_CHECK,
 * AddressSanitizer, ThreadSanitizer) wait for every worker, so `live 0` stays checked. */
#ifndef FIC_MT_STOP_MS
#  define FIC_MT_STOP_MS 100
#endif
#if defined(FIC_STATS) || defined(FIC_DROP_ALL) || defined(FIC_CHECK) || defined(FIC_MT_TSAN) || defined(__SANITIZE_ADDRESS__)
#  define FIC_MT_JOIN_ALL 1
#elif defined(__has_feature)
#  if __has_feature(address_sanitizer)
#    define FIC_MT_JOIN_ALL 1
#  endif
#endif

#ifndef _WIN32                                                     /* WIN-B: fic_mt_win.h */
/* stdout for this thread, waiting at most FIC_MT_STOP_MS: a thread that holds it may be blocked for ever on a full pipe */
static int fic_mt_stdout_lock(void) {
  double end = fic_mt_mono_ms() + FIC_MT_STOP_MS;
  while (ftrylockfile(stdout) != 0) {
    struct timespec d;
    if (fic_mt_mono_ms() >= end) return 0;
    d.tv_sec = 0; d.tv_nsec = 500000L; nanosleep(&d, NULL);
  }
  return 1;
}
#endif

/* the end of the program from a thread beside others (T1c-3 S1): the first one wins, the others wait for it to end the process. No
   thread is inside a line of stdout when it is flushed; when stdout cannot be had in time, what it buffers is lost */
static int fic_mt_ending;                                          /* atomic */
static void fic_mt_finish(int code) __attribute__((noreturn));
static void fic_mt_finish(int code) {
  if (__atomic_exchange_n(&fic_mt_ending, 1, __ATOMIC_ACQ_REL)) for (;;) {     /* not pause(): WASI does not declare it */
    struct timespec d;
    d.tv_sec = 1; d.tv_nsec = 0; nanosleep(&d, NULL);
  }
#ifdef _WIN32
  fic_mt_win_flush(1, FIC_MT_STOP_MS);
#else
  if (fic_mt_stdout_lock()) fflush(stdout);                        /* never unlocked: nobody writes after it */
#endif
  _exit(code);
}

/* S4: `exit` in an MT program with workers (the macro of fic_mt_exit.h): a crash (the mailbox of another process, a Lazy value that needs
   itself, Debug.todo, a refused value of the host), which has written its message. With one thread the library's exit, as in ST mode */
static void fic_mt_exit(int code) {
  if (fic_mt_nw == 0) fic_mt_exit_lib(code);
  fic_mt_finish(code);
}
/* stdout before the message of a crash that a worker can reach: flushed as in ST mode, but not waited for without end */
static void fic_mt_crash_flush(void) {
#ifdef _WIN32
  fic_mt_win_flush(0, FIC_MT_STOP_MS);
#else
  if (fic_mt_stdout_lock()) { fflush(stdout); funlockfile(stdout); }
#endif
}

/* the last act of a worker */
static void fic_mt_worker_left(void) {
  pthread_mutex_lock(&fic_mt_left_mu);
  fic_mt_left_n++;
  pthread_cond_signal(&fic_mt_left_cv);
  pthread_mutex_unlock(&fic_mt_left_mu);
}
#ifndef FIC_MT_JOIN_ALL
/* 1 when every worker has left within FIC_MT_STOP_MS (the condition variable counts on the monotonic clock) */
static int fic_mt_all_left(void) {
  double end = fic_mt_mono_ms() + FIC_MT_STOP_MS;
  int r = 0, all;
  pthread_mutex_lock(&fic_mt_left_mu);
  while (fic_mt_left_n != fic_mt_nw && r != ETIMEDOUT) r = fic_mt_cond_until(&fic_mt_left_cv, &fic_mt_left_mu, end);
  all = fic_mt_left_n == fic_mt_nw;
  pthread_mutex_unlock(&fic_mt_left_mu);
  return all;
}
#endif

static void fic_mt_stop_request(void) {
  uint32_t i;
  if (fic_mt_nw == 0) return;                                      /* one thread: the loop thread sees the code itself */
  __atomic_store_n(&fic_mt_stop_flag, 1, __ATOMIC_RELEASE);
  for (i = 0; i < fic_mt_nw; i++) { pthread_mutex_lock(&fic_mt_ws[i].mu); pthread_cond_signal(&fic_mt_ws[i].cv); pthread_mutex_unlock(&fic_mt_ws[i].mu); }
  if (fic_mt_self != 0) fic_post(fic_mt_nop, NULL);
}

/* the items posted to the loop thread after its last turn (S3; after the join): dropped, not run. Other posts (completions of
   asynchronous extern tasks, fic_post of the user's C) stay in the queue, in order: fic_ffi_async.h's teardown drains them */
static void fic_mt_posts_drop(void) {
  fic_post_item *it, *keep = NULL, **at = &keep;
  FIC_POST_INIT();
  FIC_POST_LOCK();
  it = fic_post_head; fic_post_head = fic_post_tail = NULL;
  while (it != NULL) {
    fic_post_item *next = it->next;
    if (it->fn == fic_mt_loop_item || it->fn == fic_mt_nop) {
      if (it->fn == fic_mt_loop_item) fic_mt_item_drop((fic_mt_item *)it->env);
      free(it);
    } else { it->next = NULL; *at = it; at = &it->next; fic_post_tail = it; }
    it = next;
  }
  fic_post_head = keep;                                            /* the wake byte of a queue that is not empty is still in the pipe */
  FIC_POST_UNLOCK();
}

/* the start of fic_platform_teardown (loop thread): stop and join the workers (or end at once, above), then free what is left: their run
   queues and timers, their inboxes, the post queue, the proxies. One thread is left, and each of these holds counts of its own, so the order
   is free; it comes before fic_conc_teardown, which gives up the records' processes */
static void fic_mt_workers_stop(void) {
  uint32_t i;
  if (fic_mt_nw == 0) return;
  fic_mt_stop_request();
#ifndef FIC_MT_JOIN_ALL
  if (!fic_mt_all_left())                                          /* S1: a worker is inside a long step: the program ends without it */
#ifdef FIC_IO_H
    fic_mt_finish(fic_io_status());
#else
    fic_mt_finish(0);
#endif
#endif
#ifdef _WIN32
  for (i = 0; i < fic_mt_nw; i++) fic_mt_thread_join(fic_mt_ws[i].th);
#else
  for (i = 0; i < fic_mt_nw; i++) pthread_join(fic_mt_ws[i].th, NULL);
#endif
  FIC_MT_DOM_ALL();
  for (i = 0; i < fic_mt_nw; i++) fic_mt_left_drop(&fic_mt_ws[i]);
  fic_mt_sh_drop();                                                /* MT-F2: the processes that never started */
  for (i = 0; i < fic_mt_nw; i++) {
    fic_mt_item *it = fic_mt_ws[i].head;
    while (it != NULL) { fic_mt_item *next = it->next; fic_mt_item_drop(it); it = next; }
    pthread_mutex_destroy(&fic_mt_ws[i].mu); pthread_cond_destroy(&fic_mt_ws[i].cv);
  }
#ifdef FIC_HOST_RX
  fic_mt_rx_drop();                                                /* T1c-4 */
#endif
  fic_mt_posts_drop();
  fic_mt_proxies_free();
  pthread_cond_destroy(&fic_mt_left_cv);
  free(fic_mt_ws); fic_mt_ws = NULL; fic_mt_nw = 0;
}
