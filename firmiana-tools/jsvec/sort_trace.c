/* JS-c1: the comparison trace of runtime/fmn_sort.h's Powersort, for firmiana-tools/jsvec/test_vector.js. Arguments: n seed mode.
   The elements are the ids 0..n-1. mode 0: a consistent order on keys (id * 7919) % m with ties; mode 1: an inconsistent comparator (a
   hash of the seed, the two ids and the call number). Prints the number of calls, a hash of the call sequence and the final order. */
#include <stdio.h>
#include <stdint.h>
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"
#include "fmn_vector.h"
#include "fmn_closure.h"
#include "fmn_sort.h"

static uint64_t seed, calls, trace; static int mode; static int64_t m;
static uint64_t mix(uint64_t x) { x ^= x >> 33; x *= 0xff51afd7ed558ccdull; x ^= x >> 33; x *= 0xc4ceb9fe1a85ec53ull; x ^= x >> 33; return x; }
static int gt(void *c, const void *pa, const void *pb) {
  int64_t a = *(const int64_t *)pa, b = *(const int64_t *)pb; int r; (void)c;
  calls++;
  trace = mix(trace ^ (uint64_t)(a * 1000003 + b));
  if (mode == 0) r = (a * 7919) % m > (b * 7919) % m;
  else r = (int)(mix(seed ^ (uint64_t)a * 31 ^ (uint64_t)b * 1009 ^ calls) & 1);
  return r;
}
int main(int argc, char **argv) {
  int64_t n = argc > 1 ? atoll(argv[1]) : 10, i, *v;
  seed = argc > 2 ? strtoull(argv[2], NULL, 10) : 1; mode = argc > 3 ? atoi(argv[3]) : 0;
  m = n / 3 + 1;
  v = malloc((size_t)(n + 1) * sizeof *v);
  for (i = 0; i < n; i++) v[i] = i;
  fmn_ps_sort_inl(v, n, sizeof *v, gt, NULL);
  printf("%llu %llu", (unsigned long long)calls, (unsigned long long)trace);
  for (i = 0; i < n; i++) printf(" %lld", (long long)v[i]);
  printf("\n");
  return 0;
}
