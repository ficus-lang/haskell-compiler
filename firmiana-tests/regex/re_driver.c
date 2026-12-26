/* Engine-level driver for the differential test (firmiana-tests/regex/run_diff.py): reads cases from stdin, one per line,
   "flags<TAB>pattern<TAB>subject" (\n, \t and \\ escaped), prints the matches of the matchAll iteration (the rule of L24):
   "N" for an invalid pattern, else the list of "start,end,startindex|g1s,g1e|..." joined by ";". Build: see run_diff.py. */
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
#include "fmn_regex.h"
#include "fmn_regex_first.h"      /* RT-PERF2 5: the set of first bytes (emitted after fmn_regex.h) */

static size_t unesc(char *s) {
  char *o = s, *p = s;
  while (*p) {
    if (*p == '\\' && p[1]) { p++; *o++ = *p == 'n' ? '\n' : *p == 't' ? '\t' : *p; p++; } else *o++ = *p++;
  }
  *o = 0;
  return (size_t)(o - s);
}

int main(void) {
  static char line[1 << 20];
  while (fgets(line, sizeof line, stdin)) {
    char *t1, *t2, *nl;
    fmn_ref re, pat, sub;
    int64_t from = 0, fromindex = 0, len;
    int first = 1;
    nl = strchr(line, '\n'); if (nl) *nl = 0;
    t1 = strchr(line, '\t'); if (!t1) continue; *t1++ = 0;
    t2 = strchr(t1, '\t'); if (!t2) continue; *t2++ = 0;
    { size_t lp = unesc(t1), ls = unesc(t2);
      pat = fmn_str_new(t1, (int64_t)lp); sub = fmn_str_new(t2, (int64_t)ls); }
    re = fmn_re_compile(atoi(line), pat);
    if (!fmn_re_valid(re)) { printf("N\n"); fmn_drop(re); fmn_drop(pat); fmn_drop(sub); continue; }
    len = FMN_STR(sub)->len;
    while (from <= len) {
      fmn_ref c = fmn_re_exec(re, sub, from, fromindex);
      int64_t g, n = fmn_re_groups(re);
      if (!fmn_re_found(c)) { fmn_drop(c); break; }
      printf("%s%lld,%lld,%lld", first ? "" : ";", (long long)fmn_re_cap(c, 0), (long long)fmn_re_cap(c, 1), (long long)fmn_re_cap(c, 2));
      for (g = 1; g <= n; g++) printf("|%lld,%lld", (long long)fmn_re_cap(c, 2 + 2 * g), (long long)fmn_re_cap(c, 3 + 2 * g));
      first = 0;
      if (fmn_re_cap(c, 1) == fmn_re_cap(c, 0)) { from = fmn_re_advance(sub, fmn_re_cap(c, 1)); fromindex = fmn_re_cap(c, 3) + (from - fmn_re_cap(c, 1) == 4 ? 2 : 1); }
      else { from = fmn_re_cap(c, 1); fromindex = fmn_re_cap(c, 3); }
      fmn_drop(c);
    }
    printf("\n");
    fmn_drop(re); fmn_drop(pat); fmn_drop(sub);
  }
  return 0;
}
