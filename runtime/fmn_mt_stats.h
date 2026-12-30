/* fmn_mt_stats.h -- T1c-1: the counters of the runtime, per thread (MT mode; fmn_rt.h includes it in place of the ST declarations, see
 * fmn_mt_base.h). Each thread counts in its own FMN_TLS copy; the live count of one thread can go below zero (it frees cells another
 * thread made), only the sum means something. A thread that ends adds its counters to global sums (fmn_mt_stats_fold, called by
 * fmn_mt_thread_end); fmn_shutdown adds those sums to the counters of the thread that shuts down (fmn_mt_stats_collect), so its report
 * and its `live 0` check cover the whole program. The peak is the largest peak of one thread. T1c-3: a peak taken while the thread's
 * count was below zero (wrapped: a worker frees what others made) is no peak and is dropped (FMN_MT_PEAK_OK). */
#define FMN_MT_PEAK_OK(x) ((x) < ((size_t)-1) / 2)
#ifdef FMN_COUNTING                                      /* RT-PERF2 3: see fmn_rt.h */
static FMN_TLS FMN_UNUSED size_t fmn_live_objects, fmn_total_allocs;
#endif
#ifdef FMN_STATS
static FMN_TLS size_t fmn_n_dup, fmn_n_drop, fmn_n_free_slow, fmn_n_reuse_hit, fmn_n_reuse_miss, fmn_peak_live;
static FMN_TLS size_t fmn_n_inplace, fmn_n_copied, fmn_n_pap_steal, fmn_n_clo_steal;
static FMN_TLS size_t fmn_n_vcopy;
#  define FMN_STAT(x) (x)
#  define FMN_MT_COUNTERS(X) X(fmn_live_objects) X(fmn_total_allocs) X(fmn_n_dup) X(fmn_n_drop) X(fmn_n_free_slow) X(fmn_n_reuse_hit) \
     X(fmn_n_reuse_miss) X(fmn_n_inplace) X(fmn_n_copied) X(fmn_n_pap_steal) X(fmn_n_clo_steal) X(fmn_n_vcopy)
#else
#  define FMN_STAT(x) ((void)0)
#  ifdef FMN_COUNTING
#    define FMN_MT_COUNTERS(X) X(fmn_live_objects) X(fmn_total_allocs)
#  else
#    define FMN_MT_COUNTERS(X)
#  endif
#endif
#define FMN_MT_SUM_DECL(v) size_t v;
static struct { FMN_MT_COUNTERS(FMN_MT_SUM_DECL) size_t peak; } fmn_mt_sums FMN_UNUSED;    /* of the threads that ended */
static unsigned char fmn_mt_sums_lock;
#undef FMN_MT_SUM_DECL

/* this thread's counters into the sums (the thread ends) */
static void fmn_mt_stats_fold(void) {
#define FMN_MT_FOLD(v) fmn_mt_sums.v += v; v = 0;
  FMN_MT_LOCK(fmn_mt_sums_lock);
  FMN_MT_COUNTERS(FMN_MT_FOLD)
#ifdef FMN_STATS
  if (FMN_MT_PEAK_OK(fmn_peak_live) && fmn_peak_live > fmn_mt_sums.peak) fmn_mt_sums.peak = fmn_peak_live;
  fmn_peak_live = 0;
#endif
  FMN_MT_UNLOCK(fmn_mt_sums_lock);
#undef FMN_MT_FOLD
}
/* the sums into this thread's counters (at fmn_shutdown, after the other threads ended) */
static void fmn_mt_stats_collect(void) {
#define FMN_MT_TAKE(v) v += fmn_mt_sums.v; fmn_mt_sums.v = 0;
  FMN_MT_LOCK(fmn_mt_sums_lock);
  FMN_MT_COUNTERS(FMN_MT_TAKE)
#ifdef FMN_STATS
  if (!FMN_MT_PEAK_OK(fmn_peak_live)) fmn_peak_live = 0;
  if (fmn_mt_sums.peak > fmn_peak_live) fmn_peak_live = fmn_mt_sums.peak;
  fmn_mt_sums.peak = 0;
#endif
  FMN_MT_UNLOCK(fmn_mt_sums_lock);
#undef FMN_MT_TAKE
}
