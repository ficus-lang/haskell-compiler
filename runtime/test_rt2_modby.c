/* Standalone test of RT-PERF2 1: fic_modby takes a path for a positive power of two (the low bits of x, floored for a negative x). The result must equal
   the general formula (the one before) for every x: checked for every power of two from 1 to 2^62, for the moduli around them (a power of two plus or
   minus 1, its negative, which is not a power of two here), 0, -1, INT64_MIN, INT64_MAX, and for x = 0, small values of both signs, values around every
   power of two, INT64_MIN, INT64_MAX and 200,000 pseudo random values. Also fic_remby stays as it was (truncated). */
#include <stdio.h>
#include "fic_rt.h"
#include "fic_pool.h"
#include "fic_base.h"
#include "fic_string.h"
#include "fic_num.h"

static int failures;
static int64_t ref_modby(int64_t m, int64_t x) {      /* the formula of fic_modby before RT-PERF2 */
  int64_t r;
  if (m == 0 || m == -1) return 0;
  r = x % m;
  return ((r > 0 && m < 0) || (r < 0 && m > 0)) ? r + m : r;
}
static uint64_t rng = 88172645463325252ull;
static int64_t next(void) { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return (int64_t)rng; }
static int64_t n_checked;
static void one(int64_t m, int64_t x) {
  int64_t a = fic_modby(m, x), b = ref_modby(m, x);
  n_checked++;
  if (a != b && failures < 20) { printf("FAIL modBy %lld %lld = %lld, expected %lld\n", (long long)m, (long long)x, (long long)a, (long long)b); failures++; }
}
static void all_x(int64_t m) {
  int64_t k, d, i;
  one(m, 0); one(m, INT64_MIN); one(m, INT64_MAX); one(m, INT64_MIN + 1); one(m, INT64_MAX - 1);
  for (i = -70; i <= 70; i++) one(m, i);
  for (k = 0; k < 63; k++) for (d = -2; d <= 2; d++) { int64_t p = (int64_t)1 << k; one(m, p + d); one(m, -p + d); }
  for (i = 0; i < 200; i++) one(m, next());
}

int main(void) {
  int64_t k, d, i;
  for (k = 0; k < 63; k++) {
    int64_t p = (int64_t)1 << k;
    for (d = -1; d <= 1; d++) { all_x(p + d); all_x(-(p + d)); }
    all_x(-p);
  }
  all_x(0); all_x(-1); all_x(INT64_MIN); all_x(INT64_MAX); all_x(10); all_x(1000003); all_x(-7);
  for (i = 0; i < 2000; i++) { int64_t m = next(); all_x(m); all_x(m >> (next() & 63)); }
  if (fic_modby(8, -1) != 7 || fic_modby(8, -9) != 7 || fic_modby(8, 9) != 1 || fic_modby(1, -5) != 0 || fic_modby(1, 5) != 0 ||
      fic_modby((int64_t)1 << 62, -1) != INT64_MAX >> 1 || fic_modby(-8, 9) != -7 || fic_modby(0, 9) != 0) { printf("FAIL spot values\n"); failures++; }
  if (fic_remby(8, -9) != -1 || fic_remby(8, 9) != 1 || fic_remby(0, 9) != 0) { printf("FAIL remainderBy\n"); failures++; }
  if (failures == 0 && n_checked > 1000000) printf("ok   modBy equals the general formula for %s\n", "powers of two, their neighbours, negative moduli and extreme values");
  return failures != 0;
}
