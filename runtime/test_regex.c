/* Standalone test of fmn_regex.h (decision L24): every kernel (compile, valid, groups, exec, found, cap, slice, size, advance) with a
   shared and a unique Regex, an invalid pattern and a search without a match; the count of live objects is compared before and after
   each group of calls (a leak or a double free shows under ASan); the two resource limits (steps and stack) are reached with the hook
   of fmn_re_exhausted. Built with -DFMN_RC -DFMN_RE_BUDGET=3000000ull -DFMN_RE_MAX_STACK=65536 (see test.sh). The correctness of the matcher
   itself is tested against node's RegExp (firmiana-tests/regex). */
#ifndef FMN_COUNT_OBJECTS
#define FMN_COUNT_OBJECTS 1        /* RT-PERF2 3: this test reads the allocation counters */
#endif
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

static int bad = 0;
static const char *last_limit = NULL;
static void hook(const char *what) { last_limit = what; }

static fmn_ref S(const char *s) { return fmn_str_new(s, (int64_t)strlen(s)); }

static void check_live(const char *what, size_t before) {
  if (fmn_live_objects != before) { printf("LEAK %s: %zu live objects, %zu before\n", what, fmn_live_objects, before); bad = 1; }
}

/* all the matches of re in text with the matchAll rule, printed as start-end@index and the groups */
static void all(fmn_ref re, const char *text, int flags_unused) {
  fmn_ref s = S(text);
  int64_t from = 0, fromindex = 0, g, n = fmn_re_groups(re);
  (void)flags_unused;
  printf("  /%s/ ", text);
  while (from <= fmn_re_size(s)) {
    fmn_ref c = fmn_re_exec(re, s, from, fromindex), t;
    if (!fmn_re_found(c)) { fmn_drop(c); break; }
    t = fmn_re_slice(s, fmn_re_cap(c, 0), fmn_re_cap(c, 1));
    printf("[%lld-%lld@%lld '%s'", (long long)fmn_re_cap(c, 0), (long long)fmn_re_cap(c, 1), (long long)fmn_re_cap(c, 2), FMN_STR(t)->data);
    fmn_drop(t);
    for (g = 1; g <= n; g++) {
      if (fmn_re_cap(c, 2 + 2 * g) < 0) printf(" -");
      else { t = fmn_re_slice(s, fmn_re_cap(c, 2 + 2 * g), fmn_re_cap(c, 3 + 2 * g)); printf(" '%s'", FMN_STR(t)->data); fmn_drop(t); }
    }
    printf("]");
    if (fmn_re_cap(c, 1) == fmn_re_cap(c, 0)) { from = fmn_re_advance(s, fmn_re_cap(c, 1)); fromindex = fmn_re_cap(c, 3) + (from - fmn_re_cap(c, 1) == 4 ? 2 : 1); }
    else { from = fmn_re_cap(c, 1); fromindex = fmn_re_cap(c, 3); }
    fmn_drop(c);
  }
  printf("\n");
  fmn_drop(s);
}

static fmn_ref comp(const char *pat, int flags) { fmn_ref p = S(pat), r = fmn_re_compile(flags, p); fmn_drop(p); return r; }

int main(void) {
  size_t before = fmn_live_objects;
  fmn_ref re, bad_re, text, c, t;
  fmn_re_exhausted_hook = hook;

  printf("compile and valid\n");
  re = comp("(a)(b)?", 0);
  printf("  valid %d groups %lld\n", fmn_re_valid(re), (long long)fmn_re_groups(re));
  { const char *invalid[] = { "(", ")", "[", "a{2,1}", "*", "a**", "(?<n>x)(?<n>y)", "(?<n>x)\\k<m>", "(?<1>x)", "(?<n>x)\\k", "(?i)a", "x{1}{2}", "^*", "\\", "[z-a]", "(?<=a)*" };
    size_t i;
    for (i = 0; i < sizeof invalid / sizeof *invalid; i++) {
      bad_re = comp(invalid[i], 0);
      printf("  %-9s valid %d\n", invalid[i], fmn_re_valid(bad_re));
      c = fmn_re_exec(bad_re, text = S("abc"), 0, 0);                  /* an invalid Regex finds nothing */
      if (fmn_re_found(c)) { printf("  invalid regex found something\n"); bad = 1; }
      fmn_drop(c); fmn_drop(text); fmn_drop(bad_re);
    } }
  check_live("compile", before + 1);

  printf("exec, found, cap, slice, size, advance\n");
  all(re, "a ab b", 0);
  all(re, "", 0);
  all(re, "xyz", 0);
  { fmn_ref u = comp("[a-z]*", 0); all(u, "ab 12 c", 0); all(u, "é😣z", 0); fmn_drop(u); }
  { fmn_ref u = comp("", 0); all(u, "aé😣", 0); fmn_drop(u); }
  { fmn_ref u = comp("(?<=(\\d+))x|(?=(a))\\2?", 0); all(u, "12x a", 0); fmn_drop(u); }
  { fmn_ref u = comp("(?<q>a)(?<r>b)?\\k<q>|\\k<q>x", 0); printf("  named valid %d groups %lld\n", fmn_re_valid(u), (long long)fmn_re_groups(u)); all(u, "aba aa x", 0); fmn_drop(u); }
  { fmn_ref u = comp("\\k<n>", 0); all(u, "k<n>", 0); fmn_drop(u); }
  { fmn_ref u = comp("(a)|\\1b", 1); all(u, "Ab B", 0); fmn_drop(u); }
  { fmn_ref u = comp("^a|b$", 2); all(u, "a\nb\na\nb", 0); fmn_drop(u); }
  { fmn_ref u = comp("(?:(a)|b)+?c", 0); all(u, "abc", 0); fmn_drop(u); }
  { fmn_ref u = comp("(z)((a+)?(b+)?(c))*", 0); all(u, "zaacbbbcac", 0); fmn_drop(u); }
  text = S("a😣b");
  printf("  size %lld units %lld advance %lld %lld %lld %lld %lld\n", (long long)fmn_re_size(text), (long long)FMN_STR(text)->units, (long long)fmn_re_advance(text, 0),
         (long long)fmn_re_advance(text, 1), (long long)fmn_re_advance(text, 5), (long long)fmn_re_advance(text, 6), (long long)fmn_re_advance(text, 99));
  t = fmn_re_slice(text, 1, 5); printf("  slice 1 5 '%s'\n", FMN_STR(t)->data); fmn_drop(t);
  t = fmn_re_slice(text, 5, -1); printf("  slice 5 end '%s'\n", FMN_STR(t)->data); fmn_drop(t);
  t = fmn_re_slice(text, 7, 2); printf("  slice 7 2 '%s' (%lld)\n", FMN_STR(t)->data, (long long)FMN_STR(t)->len); fmn_drop(t);
  c = fmn_re_exec(re, text, 99, 0); printf("  from beyond the end: found %d\n", fmn_re_found(c)); fmn_drop(c);
  c = fmn_re_exec(re, text, -1, 0); printf("  from negative: found %d\n", fmn_re_found(c)); fmn_drop(c);
  fmn_drop(text);
  check_live("matching", before + 1);

  printf("equality\n");
  { fmn_ref x = comp("a+", 0), y = comp("a+", 0), z = comp("a+", 1), w = comp("(", 0), v = comp("[", 0);
    printf("  same %d different flags %d different pattern %d two invalid %d\n", fmn_re_eq(x, y), fmn_re_eq(x, z), fmn_re_eq(x, re), fmn_re_eq(w, v));
    fmn_drop(x); fmn_drop(y); fmn_drop(z); fmn_drop(w); fmn_drop(v); }

  printf("resource limits\n");
  { fmn_ref u = comp("(a*)*b", 0), s = S("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaac");
    last_limit = NULL; c = fmn_re_exec(u, s, 0, 0); printf("  catastrophic: %s, found %d\n", last_limit ? last_limit : "no limit", fmn_re_found(c)); fmn_drop(c);
    fmn_drop(u); fmn_drop(s); }
  { fmn_ref u = comp("(?:a|b)*c", 0), s;
    char *big = (char *)malloc(200001);
    size_t i;
    for (i = 0; i < 200000; i++) big[i] = (i & 1) ? 'b' : 'a';
    big[200000] = 0;
    s = S(big);
    last_limit = NULL; c = fmn_re_exec(u, s, 0, 0); printf("  deep stack: %s, found %d\n", last_limit ? last_limit : "no limit", fmn_re_found(c)); fmn_drop(c);
    fmn_drop(u); fmn_drop(s); free(big); }
  { fmn_ref u = comp("[ab]*c", 0), s;                 /* one backtrack record for the whole run: no limit, however long the text */
    char *big = (char *)malloc(1000001);
    size_t i;
    for (i = 0; i < 1000000; i++) big[i] = (i & 1) ? 'b' : 'a';
    big[999999] = 'c'; big[1000000] = 0;
    s = S(big);
    last_limit = NULL; c = fmn_re_exec(u, s, 0, 0); printf("  long run: %s, found %d\n", last_limit ? last_limit : "no limit", fmn_re_found(c)); fmn_drop(c);
    fmn_drop(u); fmn_drop(s); free(big); }
  check_live("limits", before + 1);

  fmn_drop(re);
  check_live("end", before);
  printf("live objects at the end: %zu\n", fmn_live_objects - before);
  return bad;
}
