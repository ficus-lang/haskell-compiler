/* Standalone test of fmn_fdlibm.h (decision L18): the results of node (V8's Math.*) for 47 edge values and 60 generated inputs per
   function (test_fdlibm_cases.h, written by gen_fdlibm_test.js), compared bit for bit.
   The large differential test is fdlibm_diff.sh. Build and run: runtime/test.sh */
#include <stdio.h>
#include <string.h>
#include "fmn_fdlibm.h"
#include "test_fdlibm_cases.h"

static double fromhex(unsigned long long b) { double d; memcpy(&d, &b, 8); return d; }
static int same(double a, double b) { return (a != a && b != b) || memcmp(&a, &b, 8) == 0; }
static int failures = 0, total = 0;
#define CASES1(name, fn) do { unsigned i; for (i = 0; i < sizeof fdc_##name / sizeof fdc_##name[0]; i++) { double x = fromhex(fdc_##name[i][0]), want = fromhex(fdc_##name[i][1]), got = fn(x); total++; \
  if (!same(got, want)) { if (failures++ < 20) printf("FAIL " #name "(%.17g) = %.17g, node %.17g\n", x, got, want); } } } while (0)
#define CASES2(name, fn, ok) do { unsigned i; for (i = 0; i < sizeof fdc_##name / sizeof fdc_##name[0]; i++) { double x = fromhex(fdc_##name[i][0]), y = fromhex(fdc_##name[i][1]), want = fromhex(fdc_##name[i][2]), got = fn(x, y); total++; \
  if (!ok(got, want)) { if (failures++ < 20) printf("FAIL " #name "(%.17g, %.17g) = %.17g, node %.17g\n", x, y, got, want); } } } while (0)

int main(void) {
  CASES1(sin, fmn_fd_sin); CASES1(cos, fmn_fd_cos); CASES1(tan, fmn_fd_tan); CASES1(asin, fmn_fd_asin); CASES1(acos, fmn_fd_acos); CASES1(atan, fmn_fd_atan);
  CASES1(exp, fmn_fd_exp); CASES1(log, fmn_fd_log); CASES1(log2, fmn_fd_log2); CASES1(log10, fmn_fd_log10); CASES1(log1p, fmn_fd_log1p); CASES1(expm1, fmn_fd_expm1);
  CASES1(sinh, fmn_fd_sinh); CASES1(cosh, fmn_fd_cosh); CASES1(tanh, fmn_fd_tanh); CASES1(asinh, fmn_fd_asinh); CASES1(acosh, fmn_fd_acosh); CASES1(atanh, fmn_fd_atanh);
  CASES1(cbrt, fmn_fd_cbrt);
  CASES2(atan2, fmn_fd_atan2, same); CASES2(pow, fmn_fd_pow, same);
  if (fmn_fd_logbase(10.0, 1000.0) != 3.0 || fmn_fd_logbase(2.0, 8.0) != 3.0) { printf("FAIL logbase\n"); failures++; }
  if (failures) { printf("%d failure(s) of %d\n", failures, total); return 1; }
  printf("fdlibm tests ok (%d cases)\n", total);
  return 0;
}
