/* fic_mt_stats.h -- T1c-1: the counters of the runtime, per thread (MT mode; fic_rt.h includes it in place of the ST declarations, see
 * fic_mt_base.h). Each thread counts in its own FIC_TLS copy; the live count of one thread can go below zero (it frees cells another
 * thread made), only the sum means something. A thread that ends adds its counters to global sums (fic_mt_stats_fold, called by
 * fic_mt_thread_end); fic_shutdown adds those sums to the counters of the thread that shuts down (fic_mt_stats_collect), so its report
 * and its `live 0` check cover the whole program. The peak is the largest peak of one thread. T1c-3: a peak taken while the thread's
 * count was below zero (wrapped: a worker frees what others made) is no peak and is dropped (FIC_MT_PEAK_OK). */
#define FIC_MT_PEAK_OK(x) ((x) < ((size_t)-1) / 2)
#ifdef FIC_COUNTING                                      /* RT-PERF2 3: see fic_rt.h */
static FIC_TLS size_t fic_live_objects, fic_total_allocs;
#endif
#ifdef FIC_STATS
static FIC_TLS size_t fic_n_dup, fic_n_drop, fic_n_free_slow, fic_n_reuse_hit, fic_n_reuse_miss, fic_peak_live;
static FIC_TLS size_t fic_n_inplace, fic_n_copied, fic_n_pap_steal, fic_n_clo_steal;
static FIC_TLS size_t fic_n_vcopy;
#  define FIC_STAT(x) (x)
#  define FIC_MT_COUNTERS(X) X(fic_live_objects) X(fic_total_allocs) X(fic_n_dup) X(fic_n_drop) X(fic_n_free_slow) X(fic_n_reuse_hit) \
     X(fic_n_reuse_miss) X(fic_n_inplace) X(fic_n_copied) X(fic_n_pap_steal) X(fic_n_clo_steal) X(fic_n_vcopy)
#else
#  define FIC_STAT(x) ((void)0)
#  ifdef FIC_COUNTING
#    define FIC_MT_COUNTERS(X) X(fic_live_objects) X(fic_total_allocs)
#  else
#    define FIC_MT_COUNTERS(X)
#  endif
#endif
#define FIC_MT_SUM_DECL(v) size_t v;
static struct { FIC_MT_COUNTERS(FIC_MT_SUM_DECL) size_t peak; } fic_mt_sums FIC_UNUSED;    /* of the threads that ended */
static unsigned char fic_mt_sums_lock;
#undef FIC_MT_SUM_DECL

/* this thread's counters into the sums (the thread ends) */
static void fic_mt_stats_fold(void) {
#define FIC_MT_FOLD(v) fic_mt_sums.v += v; v = 0;
  FIC_MT_LOCK(fic_mt_sums_lock);
  FIC_MT_COUNTERS(FIC_MT_FOLD)
#ifdef FIC_STATS
  if (FIC_MT_PEAK_OK(fic_peak_live) && fic_peak_live > fic_mt_sums.peak) fic_mt_sums.peak = fic_peak_live;
  fic_peak_live = 0;
#endif
  FIC_MT_UNLOCK(fic_mt_sums_lock);
#undef FIC_MT_FOLD
}
/* the sums into this thread's counters (at fic_shutdown, after the other threads ended) */
static void fic_mt_stats_collect(void) {
#define FIC_MT_TAKE(v) v += fic_mt_sums.v; fic_mt_sums.v = 0;
  FIC_MT_LOCK(fic_mt_sums_lock);
  FIC_MT_COUNTERS(FIC_MT_TAKE)
#ifdef FIC_STATS
  if (!FIC_MT_PEAK_OK(fic_peak_live)) fic_peak_live = 0;
  if (fic_mt_sums.peak > fic_peak_live) fic_peak_live = fic_mt_sums.peak;
  fic_mt_sums.peak = 0;
#endif
  FIC_MT_UNLOCK(fic_mt_sums_lock);
#undef FIC_MT_TAKE
}
