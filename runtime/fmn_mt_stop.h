/* fmn_mt_stop.h -- T1c-3 (docs/notes/T1C-3-REVIEW.md M2, S1, S3, S4): the stop of the workers of an MT program and its end beside them. Not a
 * header of its own: fmn_conc.h includes it after fmn_mt_work.h when FMN_MT is defined.
 *
 * The stop request (any thread; more than once is the same): the stop flag is set, every waiting worker is woken, and a worker that asks
 * wakes the loop thread with a post. A worker stops at its next step boundary (fmn_mt_more); the loop thread stops on the exit code
 * (fmn_loop_stopped) and tears the program down. Cli.exit (fmn_io.h) makes the request from the thread that calls it; the start of the
 * teardown makes it at every end.
 *
 * The end with a worker inside a long step. A step is never interrupted, so the teardown waits FMN_MT_STOP_MS for the workers to leave;
 * if one has not, the program ends at once (fmn_mt_finish) without the teardown, which only gives memory back. What does not happen then:
 * the cancel functions of pending extern tasks and the library's atexit functions. Test builds (FMN_STATS, FMN_DROP_ALL, FMN_CHECK,
 * AddressSanitizer, ThreadSanitizer) wait for every worker, so `live 0` stays checked. */
#ifndef FMN_MT_STOP_MS
#  define FMN_MT_STOP_MS 100
#endif
#if defined(FMN_STATS) || defined(FMN_DROP_ALL) || defined(FMN_CHECK) || defined(FMN_MT_TSAN) || defined(__SANITIZE_ADDRESS__)
#  define FMN_MT_JOIN_ALL 1
#elif defined(__has_feature)
#  if __has_feature(address_sanitizer)
#    define FMN_MT_JOIN_ALL 1
#  endif
#endif

#ifndef _WIN32                                                     /* WIN-B: fmn_mt_win.h */
/* stdout for this thread, waiting at most FMN_MT_STOP_MS: a thread that holds it may be blocked for ever on a full pipe */
static int fmn_mt_stdout_lock(void) {
  double end = fmn_mt_mono_ms() + FMN_MT_STOP_MS;
  while (ftrylockfile(stdout) != 0) {
    struct timespec d;
    if (fmn_mt_mono_ms() >= end) return 0;
    d.tv_sec = 0; d.tv_nsec = 500000L; nanosleep(&d, NULL);
  }
  return 1;
}
#endif

/* the end of the program from a thread beside others (T1c-3 S1): the first one wins, the others wait for it to end the process. No
   thread is inside a line of stdout when it is flushed; when stdout cannot be had in time, what it buffers is lost */
static int fmn_mt_ending;                                          /* atomic */
static void fmn_mt_finish(int code) __attribute__((noreturn));
static void fmn_mt_finish(int code) {
  if (__atomic_exchange_n(&fmn_mt_ending, 1, __ATOMIC_ACQ_REL)) for (;;) {     /* not pause(): WASI does not declare it */
    struct timespec d;
    d.tv_sec = 1; d.tv_nsec = 0; nanosleep(&d, NULL);
  }
#ifdef _WIN32
  fmn_mt_win_flush(1, FMN_MT_STOP_MS);
#else
  if (fmn_mt_stdout_lock()) fflush(stdout);                        /* never unlocked: nobody writes after it */
#endif
  _exit(code);
}

/* S4: `exit` in an MT program with workers (the macro of fmn_mt_exit.h): a crash (the mailbox of another process, a Lazy value that needs
   itself, Debug.todo, a refused value of the host), which has written its message. With one thread the library's exit, as in ST mode */
static void fmn_mt_exit(int code) {
  if (fmn_mt_nw == 0) fmn_mt_exit_lib(code);
  fmn_mt_finish(code);
}
/* stdout before the message of a crash that a worker can reach: flushed as in ST mode, but not waited for without end */
static void fmn_mt_crash_flush(void) {
#ifdef _WIN32
  fmn_mt_win_flush(0, FMN_MT_STOP_MS);
#else
  if (fmn_mt_stdout_lock()) { fflush(stdout); funlockfile(stdout); }
#endif
}

/* the last act of a worker */
static void fmn_mt_worker_left(void) {
  pthread_mutex_lock(&fmn_mt_left_mu);
  fmn_mt_left_n++;
  pthread_cond_signal(&fmn_mt_left_cv);
  pthread_mutex_unlock(&fmn_mt_left_mu);
}
#ifndef FMN_MT_JOIN_ALL
/* 1 when every worker has left within FMN_MT_STOP_MS (the condition variable counts on the monotonic clock) */
static int fmn_mt_all_left(void) {
  double end = fmn_mt_mono_ms() + FMN_MT_STOP_MS;
  int r = 0, all;
  pthread_mutex_lock(&fmn_mt_left_mu);
  while (fmn_mt_left_n != fmn_mt_nw && r != ETIMEDOUT) r = fmn_mt_cond_until(&fmn_mt_left_cv, &fmn_mt_left_mu, end);
  all = fmn_mt_left_n == fmn_mt_nw;
  pthread_mutex_unlock(&fmn_mt_left_mu);
  return all;
}
#endif

static void fmn_mt_stop_request(void) {
  uint32_t i;
  if (fmn_mt_nw == 0) return;                                      /* one thread: the loop thread sees the code itself */
  __atomic_store_n(&fmn_mt_stop_flag, 1, __ATOMIC_RELEASE);
  for (i = 0; i < fmn_mt_nw; i++) { pthread_mutex_lock(&fmn_mt_ws[i].mu); pthread_cond_signal(&fmn_mt_ws[i].cv); pthread_mutex_unlock(&fmn_mt_ws[i].mu); }
  if (fmn_mt_self != 0) fmn_post(fmn_mt_nop, NULL);
}

/* the items posted to the loop thread after its last turn (S3; after the join): dropped, not run. Other posts (completions of
   asynchronous extern tasks, fmn_post of the user's C) stay in the queue, in order: fmn_ffi_async.h's teardown drains them */
static void fmn_mt_posts_drop(void) {
  fmn_post_item *it, *keep = NULL, **at = &keep;
  FMN_POST_INIT();
  FMN_POST_LOCK();
  it = fmn_post_head; fmn_post_head = fmn_post_tail = NULL;
  while (it != NULL) {
    fmn_post_item *next = it->next;
    if (it->fn == fmn_mt_loop_item || it->fn == fmn_mt_nop) {
      if (it->fn == fmn_mt_loop_item) fmn_mt_item_drop((fmn_mt_item *)it->env);
      free(it);
    } else { it->next = NULL; *at = it; at = &it->next; fmn_post_tail = it; }
    it = next;
  }
  fmn_post_head = keep;                                            /* the wake byte of a queue that is not empty is still in the pipe */
  FMN_POST_UNLOCK();
}

/* the start of fmn_platform_teardown (loop thread): stop and join the workers (or end at once, above), then free what is left: their run
   queues and timers, their inboxes, the post queue, the proxies. One thread is left, and each of these holds counts of its own, so the order
   is free; it comes before fmn_conc_teardown, which gives up the records' processes */
static void fmn_mt_workers_stop(void) {
  uint32_t i;
  if (fmn_mt_nw == 0) return;
  fmn_mt_stop_request();
#ifndef FMN_MT_JOIN_ALL
  if (!fmn_mt_all_left())                                          /* S1: a worker is inside a long step: the program ends without it */
#ifdef FMN_IO_H
    fmn_mt_finish(fmn_io_status());
#else
    fmn_mt_finish(0);
#endif
#endif
#ifdef _WIN32
  for (i = 0; i < fmn_mt_nw; i++) fmn_mt_thread_join(fmn_mt_ws[i].th);
#else
  for (i = 0; i < fmn_mt_nw; i++) pthread_join(fmn_mt_ws[i].th, NULL);
#endif
  FMN_MT_DOM_ALL();
  for (i = 0; i < fmn_mt_nw; i++) fmn_mt_left_drop(&fmn_mt_ws[i]);
  fmn_mt_sh_drop();                                                /* MT-F2: the processes that never started */
  for (i = 0; i < fmn_mt_nw; i++) {
    fmn_mt_item *it = fmn_mt_ws[i].head;
    while (it != NULL) { fmn_mt_item *next = it->next; fmn_mt_item_drop(it); it = next; }
    pthread_mutex_destroy(&fmn_mt_ws[i].mu); pthread_cond_destroy(&fmn_mt_ws[i].cv);
  }
#ifdef FMN_HOST_RX
  fmn_mt_rx_drop();                                                /* T1c-4 */
#endif
  fmn_mt_posts_drop();
  fmn_mt_proxies_free();
  pthread_cond_destroy(&fmn_mt_left_cv);
  free(fmn_mt_ws); fmn_mt_ws = NULL; fmn_mt_nw = 0;
}
