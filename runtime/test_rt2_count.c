/* Standalone test of RT-PERF2 3: the allocation counters (fmn_live_objects, fmn_total_allocs) exist only in builds that read them (FMN_STATS,
   FMN_DROP_ALL, FMN_SITES, FMN_UNBOX_CHECK, FMN_COUNT_OBJECTS). Built with -DEXPECT_COUNTING=1 where one of them is defined and -DEXPECT_COUNTING=0
   where none is: FMN_COUNTING must agree; allocation, reuse and free work in both (the objects keep their contents and the pool gives the cells
   back); where counting, the counts are exact. A program that is not counting does not compile a read of the counters (checked by hand: fmn_rt.h
   does not declare them there). */
#include <stdio.h>
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"

static int failures;
#define CHECK(what, cond) do { if (!(cond)) { printf("FAIL %s\n", what); failures++; } } while (0)

int main(void) {
  enum { N = 1000 };
  static fmn_ref o[N];
  int i;
#ifdef FMN_COUNTING
  CHECK("this build counts and is meant to", EXPECT_COUNTING == 1);
#else
  CHECK("this build does not count and is meant not to", EXPECT_COUNTING == 0);
#endif
#ifdef FMN_COUNTING
  size_t live0 = fmn_live_objects, total0 = fmn_total_allocs;
#endif
  for (i = 0; i < N; i++) { o[i] = (fmn_ref)fmn_alloc(sizeof(fmn_hdr) + 8, 7, 0); *(int64_t *)(o[i] + 1) = i * 5; }
#ifdef FMN_COUNTING
  CHECK("1000 allocations counted", fmn_live_objects == live0 + N && fmn_total_allocs == total0 + N);
#endif
  for (i = 0; i < N; i++) CHECK("contents", *(int64_t *)(o[i] + 1) == i * 5);
  for (i = 0; i < N; i += 2) { fmn_ref r = (fmn_ref)fmn_reuse(o[i], sizeof(fmn_hdr) + 8, 7, 0); CHECK("reuse gives the cell back", r == o[i] && r->rc == 1); }     /* a reuse allocates nothing */
#ifdef FMN_COUNTING
  CHECK("a reuse is no allocation", fmn_live_objects == live0 + N && fmn_total_allocs == total0 + N);
#endif
  for (i = 0; i < N; i++) fmn_drop(o[i]);
#ifdef FMN_COUNTING
  CHECK("everything freed", fmn_live_objects == live0 && fmn_total_allocs == total0 + N);
#endif
  for (i = 0; i < N; i++) { o[i] = (fmn_ref)fmn_alloc(sizeof(fmn_hdr) + 8, 7, 0); }       /* the freed cells come back from the pool */
  for (i = 0; i < N; i++) fmn_drop(o[i]);
#ifdef FMN_COUNTING
  CHECK("again", fmn_live_objects == live0 && fmn_total_allocs == total0 + 2 * N);
#endif
  if (failures == 0) printf("ok   the allocation counters count exactly when a build reads them\n");
  return failures != 0;
}
