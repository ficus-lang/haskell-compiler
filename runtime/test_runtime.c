/* Standalone tests of the runtime fragments (strings, Int/Float helpers, the Float formatter, Debug printers).
   The fragments have no include guards: they are one text, included in this order, as in a generated file.
   Build and run: runtime/test.sh */
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"
#include "fmn_string.h"
#include "fmn_num.h"
#include "fmn_format.h"
#include "fmn_debug.h"
#include "fmn_fdlibm.h"

static int failures = 0;
#define CHECK(c) do { if (!(c)) { printf("FAIL line %d: %s\n", __LINE__, #c); failures++; } } while (0)

static int is_str(fmn_ref s, const char *want) {
  return FMN_STR(s)->len == (int64_t)strlen(want) && memcmp(FMN_STR(s)->data, want, strlen(want)) == 0;
}
static int fmt_is(double x, const char *want) { char b[64]; fmn_fmt_float(x, b); return strcmp(b, want) == 0; }

/* SMALL-1: gcc 16.2.1 -O2 compiled !(a < b || a == b) wrongly for a NaN where `b < a` stood beside it (firmiana-tests/cte/review/
   gcc16-nan.c of H22-3): every comparison next to its mirrored ones, operands not known to the compiler */
static double nan_lim;
__attribute__((noinline)) static void nan_beside(double x, uint8_t *o) {
  o[0] = fmn_f_gt(x, nan_lim); o[1] = fmn_f_lt(x, nan_lim); o[2] = fmn_f_gt(nan_lim, x); o[3] = fmn_f_lt(nan_lim, x);
}
__attribute__((noinline)) static void nan_beside_le(double x, uint8_t *o) {
  o[0] = fmn_f_le(x, nan_lim); o[1] = fmn_f_lt(nan_lim, x); o[2] = fmn_f_ge(x, nan_lim); o[3] = fmn_f_le(nan_lim, x);
}
/* and fmn_f_cmp, which lost the NaN in `fmn_f_cmp(lim, x) > 0` while it was a == b ? 0 : a < b ? -1 : 1 */
__attribute__((noinline)) static void nan_beside_cmp(double x, int *o) {
  o[0] = x == nan_lim ? 1 : x < nan_lim ? 0 : 2; o[1] = x < nan_lim; o[2] = nan_lim == x ? 1 : nan_lim < x ? 0 : 2; o[3] = nan_lim < x;
  o[4] = fmn_f_cmp(x, nan_lim); o[5] = fmn_f_cmp(nan_lim, x); o[6] = fmn_f_cmp(x, nan_lim) > 0; o[7] = fmn_f_cmp(nan_lim, x) > 0;
  o[8] = fmn_f_cmp(x, nan_lim) <= 0; o[9] = fmn_f_cmp(nan_lim, x) >= 0;
}
/* SMALL-2: the same fault with ==, without it, and through a third value that is the NaN (docs/notes/SMALL-2.md) */
__attribute__((noinline)) static void nan_order(double a, double b, int *o) {
  o[0] = fmn_f_ge(a, b) || fmn_f_le(a, b); if (!fmn_f_eq(a, b)) o[1] = 1;
}
__attribute__((noinline)) static void nan_third(double a, double b, double c, int *o) {
  o[0] = fmn_f_lt(a, c) ? 7 : fmn_f_lt(b, a) ? 3 : 1; o[1] = fmn_f_lt(b, c) && fmn_f_ge(b, a);
  o[2] = fmn_f_ge(a, b) && fmn_f_lt(b, a); o[3] = fmn_f_lt(b, c) ? 0 : fmn_f_ge(a, c) ? 3 : 7;
}

int main(void) {
  /* strings */
  fmn_ref a = fmn_str_new("ab", 2), b = fmn_str_new("cd", 2), e = fmn_str_new("", 0);
  CHECK(is_str(fmn_str_append(a, b), "abcd"));
  CHECK(is_str(fmn_str_append(e, b), "cd"));
  CHECK(fmn_str_eq(a, fmn_str_new("ab", 2)) && !fmn_str_eq(a, b) && !fmn_str_eq(a, e));
  CHECK(fmn_str_cmp(a, b) == -1 && fmn_str_cmp(b, a) == 1 && fmn_str_cmp(a, fmn_str_new("ab", 2)) == 0);
  CHECK(fmn_str_cmp(e, a) == -1 && fmn_str_cmp(a, e) == 1 && fmn_str_cmp(a, fmn_str_new("abc", 3)) == -1);
  CHECK(fmn_str_cmp(fmn_str_new("\xc3\xa9", 2), fmn_str_new("z", 1)) == 1);     /* e-acute (U+00E9) sorts after z, as the code points do */
  CHECK(fmn_f_cmp(1.0, 2.0) == -1 && fmn_f_cmp(2.0, 2.0) == 0 && fmn_f_cmp(NAN, 1.0) == 1 && fmn_f_cmp(1.0, NAN) == 1 && fmn_f_cmp(NAN, NAN) == 1);
  CHECK(fmn_modby(5, 12) == 2 && fmn_modby(5, -12) == 3 && fmn_modby(-5, 12) == -3 && fmn_modby(-5, -12) == -2 && fmn_modby(0, 7) == 0 && fmn_modby(3, 0) == 0);
  CHECK(fmn_remby(5, 12) == 2 && fmn_remby(5, -12) == -2 && fmn_remby(-5, 12) == 2 && fmn_remby(-5, -12) == -2 && fmn_remby(0, 7) == 0 && fmn_remby(-1, 9) == 0);
  CHECK(fmn_i_cmp(-5, 3) == -1 && fmn_i_cmp(3, 3) == 0 && fmn_i_cmp(4, 3) == 1);
  /* Int helpers */
  CHECK(fmn_idiv(7, 2) == 3 && fmn_idiv(-7, 2) == -3 && fmn_idiv(5, 0) == 0);
  CHECK(fmn_idiv(INT64_MIN, -1) == INT64_MIN);
  CHECK(fmn_ipow(2, 10) == 1024 && fmn_ipow(3, 0) == 1 && fmn_ipow(2, -1) == 0 && fmn_ipow(2, 64) == 0);
  CHECK(FMN_SUB64(INT64_MIN, 1) == INT64_MAX && FMN_NEG64(INT64_MIN) == INT64_MIN);
  /* Float comparisons: NaN compares as GT, as Elm's kernel does */
  { double n = NAN;
    CHECK(!fmn_f_lt(n, 1) && !fmn_f_le(n, 1) && fmn_f_gt(n, 1) && fmn_f_ge(n, 1));
    CHECK(fmn_f_le(1, 1) && !fmn_f_gt(1, 1) && fmn_f_ge(1, 1) && fmn_f_lt(1, 2)); }
  { volatile double vn = NAN, vl = 1.5; uint8_t o[4]; nan_lim = vl;
    nan_beside(vn, o); CHECK(o[0] == 1 && o[1] == 0 && o[2] == 1 && o[3] == 0);
    nan_beside_le(vn, o); CHECK(o[0] == 0 && o[1] == 0 && o[2] == 1 && o[3] == 0); }
  { volatile double vn = NAN, vl = 1.5; int o[10], i; static const int want[10] = { 2, 0, 2, 0, 1, 1, 1, 1, 0, 1 }; nan_lim = vl;
    nan_beside_cmp(vn, o); for (i = 0; i < 10; i++) CHECK(o[i] == want[i]); }
  { volatile double vn = NAN, v1 = 1, v2 = 2; int o[4] = { 0, 0, 0, 0 };
    nan_order(vn, v1, o); CHECK(o[0] == 1 && o[1] == 1);
    nan_third(vn, v1, v2, o); CHECK(o[0] == 1 && o[1] == 1 && o[2] == 0 && o[3] == 0);
    nan_third(v2, v1, vn, o); CHECK(o[0] == 3 && o[1] == 0 && o[2] == 1 && o[3] == 3); }
  /* Int and Float to String */
  CHECK(is_str(fmn_str_from_int(-42), "-42") && is_str(fmn_str_from_int(INT64_MIN), "-9223372036854775808"));
  CHECK(fmt_is(0.1, "0.1") && fmt_is(1, "1") && fmt_is(-1.5, "-1.5") && fmt_is(100, "100") && fmt_is(0, "0"));
  CHECK(fmt_is(1e21, "1e+21") && fmt_is(1e20, "100000000000000000000") && fmt_is(1.5e-7, "1.5e-7"));
  CHECK(fmt_is(0.000001, "0.000001") && fmt_is(123456789.125, "123456789.125"));
  CHECK(fmt_is(5e-324, "5e-324") && fmt_is(1.7976931348623157e308, "1.7976931348623157e+308"));
  CHECK(fmt_is(NAN, "NaN") && fmt_is(INFINITY, "Infinity") && fmt_is(-INFINITY, "-Infinity"));
  CHECK(fmt_is(7.120236347223045e-307, "7.120236347223045e-307"));   /* a power of two: the neighbour digit */
  CHECK(is_str(fmn_str_from_float(3.25), "3.25"));
  /* Debug.toString of a String */
  CHECK(is_str(fmn_show_string(fmn_str_new("a\"b\\c\n\t", 7)), "\"a\\\"b\\\\c\\n\\t\""));
  CHECK(is_str(fmn_show_string(e), "\"\""));
  /* Int ^ negative (L4) and logBase (L5) */
  CHECK(fmn_ipow(1, -5) == 1 && fmn_ipow(-1, -3) == -1 && fmn_ipow(-1, -4) == 1 && fmn_ipow(2, -1) == 0 && fmn_ipow(0, -1) == 0 && fmn_ipow(-3, -1) == 0 && fmn_ipow(2, 10) == 1024);
  CHECK(FMN_MUL53(1192720667, 277803737) == 331342258489732608LL && FMN_MUL53(-775119345, 277803737) == -215331050661992256LL && FMN_MUL53(3, 5) == 15);      /* L31: the double product of the table in random-fork-L31.md */
  CHECK(fmn_fd_logbase(10.0, 1000.0) == 3.0 && fmn_fd_logbase(10.0, 1e6) == 6.0 && fmn_fd_logbase(2.0, 8.0) == 3.0 && fmn_fd_logbase(3.0, 9.0) > 1.99);
  /* Float to Int: Math.round ties, saturation, NaN */
  CHECK(fmn_round(2.5) == 3 && fmn_round(-2.5) == -2 && fmn_round(-0.5) == 0 && fmn_round(0.49999999999999994) == 0 && fmn_round(1.5) == 2);
  CHECK(fmn_round(-1.5) == -1 && fmn_round(4503599627370497.0) == 4503599627370497LL);
  CHECK(fmn_floor(-0.5) == -1 && fmn_ceiling(-0.5) == 0 && fmn_truncate(-2.7) == -2 && fmn_truncate(3.9e9) == 3900000000LL);
  CHECK(fmn_floor(NAN) == 0 && fmn_round(INFINITY) == INT64_MAX && fmn_truncate(-INFINITY) == INT64_MIN && fmn_ceiling(1e30) == INT64_MAX);
  /* Debug.log (the output is checked by test.sh against runtime/test_runtime.expected) */
  fmn_log(fmn_str_new("tag", 3), fmn_str_from_int(7));
  fmn_log_unit(fmn_str_new("u", 1));
  if (failures) { printf("%d failure(s)\n", failures); return 1; }
  printf("runtime tests ok\n");
  return 0;
}
