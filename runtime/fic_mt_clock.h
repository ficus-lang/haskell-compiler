/* fic_mt_clock.h -- T1c-4: the timed waits of the workers (fic_mt_work.h, fic_mt_stop.h). Not a header of its own: fic_conc.h includes it
 * before fic_mt_work.h when FIC_MT is defined. A time is in ms of the monotonic clock.
 *
 * A condition variable counts on the real clock unless pthread_condattr_setclock says otherwise. macOS has no setclock: there the wait
 * is pthread_cond_timedwait_relative_np, which takes the time left (its declaration and _SC_NPROCESSORS_ONLN need _DARWIN_C_SOURCE:
 * fic_mt_exit.h). Both may wake early; every caller tests its condition in a loop. The macOS branch was written from the documentation
 * and has never been compiled or run (docs/notes/T1C-4.md). Windows (WIN-B): winpthreads refuses CLOCK_MONOTONIC in setclock, and has
 * timedwait_relative_np too. */
static double fic_mt_mono_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (double)t.tv_sec * 1000 + (double)t.tv_nsec / 1e6; }

static struct timespec fic_mt_ts(double ms) {
  struct timespec ts;
  double s;
  long ns;
  if (ms < 0) ms = 0;
  s = (double)(int64_t)(ms / 1000);
  ns = (long)((ms - s * 1000) * 1e6);
  ts.tv_sec = (time_t)s; ts.tv_nsec = ns < 0 ? 0 : ns > 999999999L ? 999999999L : ns;
  return ts;
}

#if defined(__APPLE__) || defined(_WIN32)
#  define FIC_MT_WAIT_RELATIVE 1
#endif
static void fic_mt_cond_init(pthread_cond_t *cv) {
#ifdef FIC_MT_WAIT_RELATIVE
  pthread_cond_init(cv, NULL);
#else
  pthread_condattr_t ca;
  pthread_condattr_init(&ca);
  pthread_condattr_setclock(&ca, CLOCK_MONOTONIC);
  pthread_cond_init(cv, &ca);
  pthread_condattr_destroy(&ca);
#endif
}

/* wait for a signal until the time `until`; ETIMEDOUT when it has passed */
static int fic_mt_cond_until(pthread_cond_t *cv, pthread_mutex_t *mu, double until) {
#ifdef FIC_MT_WAIT_RELATIVE
  double left = until - fic_mt_mono_ms();
  struct timespec ts;
  if (left <= 0) return ETIMEDOUT;
  ts = fic_mt_ts(left);
  return pthread_cond_timedwait_relative_np(cv, mu, &ts);
#else
  struct timespec ts = fic_mt_ts(until);
  return pthread_cond_timedwait(cv, mu, &ts);
#endif
}
