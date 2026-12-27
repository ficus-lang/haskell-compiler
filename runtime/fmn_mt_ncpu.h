/* fmn_mt_ncpu.h -- SMALL-1 (MT-F4): the processors that the default number of workers counts (fmn_mt_work.h: one less than this,
 * without FMN_WORKERS). Not a header of its own: fmn_conc.h includes it before fmn_mt_work.h when FMN_MT is defined.
 *
 * Linux: the processors of the affinity mask of the process (taskset, a cpuset of a cgroup), not all of the machine. The raw system
 * call, because glibc declares sched_getaffinity and syscall only under _GNU_SOURCE, which the programs do not define. Where it
 * fails, and on the other systems, the processors that are online, as before. */
#ifdef __linux__
#include <sys/syscall.h>                                            /* also in fmn_mt_exit.h's list */
extern long syscall(long, ...);
#endif
static long fmn_mt_ncpus(void) {
#ifdef __linux__
  unsigned long mask[8192 / (8 * sizeof(unsigned long))], w;       /* the call fails for a kernel with more processors */
  long bytes = syscall(SYS_sched_getaffinity, 0, sizeof mask, mask), i, c = 0;
  for (i = 0; i < bytes / (long)sizeof mask[0]; i++) for (w = mask[i]; w != 0; w &= w - 1) c++;
  if (c > 0) return c;
#endif
#ifdef _WIN32
  return (long)GetActiveProcessorCount(0xFFFFu);                   /* of all processor groups */
#elif defined(_SC_NPROCESSORS_ONLN)
  return sysconf(_SC_NPROCESSORS_ONLN);
#else
  return 0;
#endif
}
