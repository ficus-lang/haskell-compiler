/* REV-3: memory over long runs. shift: 24 MB of cells of one class, all freed, then the next class (31 classes): a page keeps its class for ever.
 * same: the same work 30 times. scatter: random sizes with 24 MB live, 12 million allocations. Prints the slabs (MB) after each part. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define FMN_RC 1
#include "fmn_rt.h"
#include "fmn_pool.h"
#define MB (24u << 20)
static fmn_ref *t;
static uint64_t rs = 88172645463325252ull;
static uint32_t rnd(uint32_t n) { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (uint32_t)((rs >> 16) % n); }
static void round_(unsigned c) { size_t i, n = MB / (c * 8); for (i = 0; i < n; i++) t[i] = (fmn_ref)fmn_alloc(c * 8, 1, 0); for (i = n; i > 0; i--) { size_t j = rnd((uint32_t)i); fmn_drop(t[j]); t[j] = t[i - 1]; } }
int main(void) {
  unsigned c, k; size_t i, m = MB / 136;
  t = (fmn_ref *)calloc(MB / 16, sizeof *t);
  for (k = 0; k < 30; k++) round_(3 + k % 2);
  printf("same: %zu MB\n", fmn_slab_count);
  for (c = 2; c <= 32; c++) round_(c);
  printf("shift: %zu MB for at most 24 live\n", fmn_slab_count);
  memset(t, 0, m * sizeof *t);
  for (k = 0; k < 4; k++) { for (i = 0; i < 3000000; i++) { size_t j = rnd((uint32_t)m); if (t[j] != NULL) fmn_drop(t[j]); t[j] = (fmn_ref)fmn_alloc(8 * (2 + rnd(31)), 1, 0); } printf("scatter %u: %zu MB\n", k, fmn_slab_count); }
  return 0;
}
