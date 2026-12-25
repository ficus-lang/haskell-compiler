/* Standalone test of RT-PERF2 3: the allocation counters (fic_live_objects, fic_total_allocs) exist only in builds that read them (FIC_STATS,
   FIC_DROP_ALL, FIC_SITES, FIC_UNBOX_CHECK, FIC_COUNT_OBJECTS). Built with -DEXPECT_COUNTING=1 where one of them is defined and -DEXPECT_COUNTING=0
   where none is: FIC_COUNTING must agree; allocation, reuse and free work in both (the objects keep their contents and the pool gives the cells
   back); where counting, the counts are exact. A program that is not counting does not compile a read of the counters (checked by hand: fic_rt.h
   does not declare them there). */
#include <stdio.h>
#include "fic_rt.h"
#include "fic_pool.h"
#include "fic_base.h"

static int failures;
#define CHECK(what, cond) do { if (!(cond)) { printf("FAIL %s\n", what); failures++; } } while (0)

int main(void) {
  enum { N = 1000 };
  static fic_ref o[N];
  int i;
#ifdef FIC_COUNTING
  CHECK("this build counts and is meant to", EXPECT_COUNTING == 1);
#else
  CHECK("this build does not count and is meant not to", EXPECT_COUNTING == 0);
#endif
#ifdef FIC_COUNTING
  size_t live0 = fic_live_objects, total0 = fic_total_allocs;
#endif
  for (i = 0; i < N; i++) { o[i] = (fic_ref)fic_alloc(sizeof(fic_hdr) + 8, 7, 0); *(int64_t *)(o[i] + 1) = i * 5; }
#ifdef FIC_COUNTING
  CHECK("1000 allocations counted", fic_live_objects == live0 + N && fic_total_allocs == total0 + N);
#endif
  for (i = 0; i < N; i++) CHECK("contents", *(int64_t *)(o[i] + 1) == i * 5);
  for (i = 0; i < N; i += 2) { fic_ref r = (fic_ref)fic_reuse(o[i], sizeof(fic_hdr) + 8, 7, 0); CHECK("reuse gives the cell back", r == o[i] && r->rc == 1); }     /* a reuse allocates nothing */
#ifdef FIC_COUNTING
  CHECK("a reuse is no allocation", fic_live_objects == live0 + N && fic_total_allocs == total0 + N);
#endif
  for (i = 0; i < N; i++) fic_drop(o[i]);
#ifdef FIC_COUNTING
  CHECK("everything freed", fic_live_objects == live0 && fic_total_allocs == total0 + N);
#endif
  for (i = 0; i < N; i++) { o[i] = (fic_ref)fic_alloc(sizeof(fic_hdr) + 8, 7, 0); }       /* the freed cells come back from the pool */
  for (i = 0; i < N; i++) fic_drop(o[i]);
#ifdef FIC_COUNTING
  CHECK("again", fic_live_objects == live0 && fic_total_allocs == total0 + 2 * N);
#endif
  if (failures == 0) printf("ok   the allocation counters count exactly when a build reads them\n");
  return failures != 0;
}
