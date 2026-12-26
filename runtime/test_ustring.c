/* Standalone test of fmn_ustring.h against node (test_ustring.expected is made by gen_ustring_test.js). */
#include <stdio.h>
#include "fmn_rt.h"
#include "fmn_pool.h"
#include "fmn_base.h"
#include "fmn_string.h"
#include "fmn_num.h"
#include "fmn_format.h"
#include "fmn_closure.h"
#include "fmn_case.h"
#include "fmn_strview.h"
#include "fmn_ustring.h"
#include "test_ustring_cases.h"

static void hexs(fmn_ref s) {
  int64_t i;
  for (i = 0; i < FMN_STR(s)->len; i++) printf("%02x", (unsigned char)FMN_STR(s)->data[i]);
}

int main(void) {
  int i, k;
  static const int64_t sl[][2] = { {0, 1}, {1, 3}, {-2, 100}, {2, -1}, {3, 2}, {-100, 2}, {0, 0} };
  for (i = 0; i < FMN_UT_N; i++) {
    fmn_ref s = fmn_str_new(fmn_ut_cases[i], (int64_t)strlen(fmn_ut_cases[i])), w;
    printf("%d len %lld up ", i, (long long)fmn_us_length(s)); hexs(fmn_us_upper(s));
    printf(" lo "); hexs(fmn_us_lower(s));
    printf(" words ");
    for (w = fmn_us_words(s); w->tag != 0u; w = ((fmn_us_cell *)w)->f1) { hexs(((fmn_us_cell *)w)->f0); if (((fmn_us_cell *)w)->f1->tag != 0u) printf(","); }
    printf("\n");
    for (k = 0; k < 7; k++) { printf("%d slice %lld %lld ", i, (long long)sl[k][0], (long long)sl[k][1]); hexs(fmn_us_slice(sl[k][0], sl[k][1], s)); printf("\n"); }
    printf("%d rev ", i); hexs(fmn_us_reverse(s)); printf(" trim "); hexs(fmn_us_trim(s)); printf(" tl "); hexs(fmn_us_trim_left(s)); printf(" tr "); hexs(fmn_us_trim_right(s));
    printf(" lines ");
    for (w = fmn_us_lines(s); w->tag != 0u; w = ((fmn_us_cell *)w)->f1) { hexs(((fmn_us_cell *)w)->f0); if (((fmn_us_cell *)w)->f1->tag != 0u) printf(","); }
    printf("\n");
    for (k = 0; k < FMN_UT_P; k++) {
      fmn_ref p = fmn_str_new(fmn_ut_pats[k], (int64_t)strlen(fmn_ut_pats[k]));
      printf("%d pat %d has %d sw %d ew %d idx ", i, k, fmn_us_contains(p, s), fmn_us_starts_with(p, s), fmn_us_ends_with(p, s));
      for (w = fmn_us_indexes(p, s); w->tag != 0u; w = ((fmn_us_icell *)w)->f1) { printf("%lld", (long long)((fmn_us_icell *)w)->f0); if (((fmn_us_icell *)w)->f1->tag != 0u) printf(","); }
      printf(" split ");
      for (w = fmn_us_split(p, s); w->tag != 0u; w = ((fmn_us_cell *)w)->f1) { hexs(((fmn_us_cell *)w)->f0); if (((fmn_us_cell *)w)->f1->tag != 0u) printf(","); }
      printf("\n");
    }
  }
  for (i = 0; i < FMN_UT_M; i++) {
    fmn_ref s = fmn_str_new(fmn_ut_nums[i], (int64_t)strlen(fmn_ut_nums[i]));
    int64_t iv; double dv;
    printf("num %d int ", i);
    if (fmn_us_to_int(s, &iv)) printf("%lld", (long long)iv); else printf("N");
    printf(" float ");
    if (fmn_us_to_float(s, &dv)) { if (dv == 0 && signbit(dv)) printf("-0"); else { fmn_ref f = fmn_str_from_float(dv); fwrite(FMN_STR(f)->data, 1, (size_t)FMN_STR(f)->len, stdout); } } else printf("N");
    printf("\n");
  }
  return 0;
}
