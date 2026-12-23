/* Standalone test of RT-PERF2 5: the regex engine skips the positions where no match can start (a table of the possible first bytes made when the
   pattern is compiled, fic_regex_first.h) and tests ASCII characters without decoding (a mask of the ASCII characters in every class instruction).
   The results must equal those of the engine before (test_rt2_regex_old.h, a copy of runtime/fic_regex.h of c7768bc0): the program is built
   twice, with that header (-DFIC_RT2_OLD_ENGINE) and with the new one, and prints the same line when every match, with every group and index, of every
   case is the same: a checksum of all of them (test.sh runs both and compares them with the expected line, so a difference in either shows).
   The cases: a list of patterns with every feature the table has to be careful with (empty matches, alternatives, classes, negated classes, the i
   flag with its special case foldings, the m flag, lookahead and lookbehind, back references, anchors, word boundaries, counted repeats, lazy
   quantifiers, non-ASCII text and patterns) on a list of texts, and 400,000 random patterns on random texts (ASCII mixed with non-ASCII). Every
   search is the matchAll of Regex.find: from 0, after a match from its end, after an empty match one character further. */
#ifndef FIC_COUNT_OBJECTS
#define FIC_COUNT_OBJECTS 1
#endif
#include <stdio.h>
#include "fic_rt.h"
#include "fic_pool.h"
#include "fic_base.h"
#include "fic_string.h"
#include "fic_num.h"
#include "fic_format.h"
#include "fic_closure.h"
#include "fic_case.h"
#include "fic_strview.h"
#include "fic_ustring.h"
#include "test_rt2_regex_ref.h"
#include "fic_regex.h"
#include "fic_regex_first.h"

static uint64_t rng = 0x9E3779B97F4A7C15ull;
static uint32_t rnd(uint32_t n) { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return (uint32_t)((rng >> 11) % n); }
static int exhausted;
static void hook(const char *what) { (void)what; exhausted++; }

static int64_t n_cases, n_valid, n_matches, n_skipped, n_bad;
static uint64_t sum = 1469598103934665603ull;
static void mix(int64_t v) { int i; for (i = 0; i < 8; i++) { sum ^= (uint64_t)(v >> (8 * i)) & 0xFF; sum *= 1099511628211ull; } }

/* all the matches of the pattern in the text with the matchAll rule, as a list of numbers; by one engine (P is re for the new one, ro for the
   reference): out[0] is 1 for a valid pattern, then the number of groups, then for each match its offsets and indexes and groups. Returns the
   length, or -1 when a search ran out of steps (the two engines may differ there: the case is not compared) */
#define RUN_ENGINE(NAME, P) \
static int NAME(const char *pat, int flags, const char *text, int64_t *out, int cap) { \
  fic_ref ps = fic_str_new(pat, (int64_t)strlen(pat)), re = fic_##P##_compile(flags, ps), s = fic_str_new(text, (int64_t)strlen(text)); \
  int64_t from = 0, fromindex = 0, g, n, len = (int64_t)strlen(text); \
  int cnt = 0, matches = 0, ex0 = exhausted; \
  out[cnt++] = fic_##P##_valid(re); \
  if (fic_##P##_valid(re)) { \
    n = fic_##P##_groups(re); out[cnt++] = n; \
    while (from <= len && matches < 200) { \
      fic_ref caps = fic_##P##_exec(re, s, from, fromindex); \
      if (!fic_##P##_found(caps)) { fic_drop(caps); break; } \
      matches++; \
      if (cnt + 4 + 2 * n >= cap) abort(); \
      for (g = 0; g < 4 + 2 * n; g++) out[cnt++] = fic_##P##_cap(caps, g); \
      from = fic_##P##_cap(caps, 1); fromindex = fic_##P##_cap(caps, 3); \
      if (fic_##P##_cap(caps, 0) == fic_##P##_cap(caps, 1)) { int64_t nx = fic_##P##_advance(s, from); fromindex += 1; from = nx; if (nx > len) { fic_drop(caps); break; } } \
      fic_drop(caps); \
    } \
  } \
  fic_drop(re); fic_drop(s); fic_drop(ps); \
  return exhausted != ex0 ? -1 : cnt; \
}
RUN_ENGINE(run_new, re)
RUN_ENGINE(run_ref, ro)

static void run_case(const char *pat, int flags, const char *text) {
  static int64_t a[4096], b[4096];
  int na = run_new(pat, flags, text, a, 4096), nb = run_ref(pat, flags, text, b, 4096), i;
  n_cases++;
  if (na < 0 || nb < 0) { n_skipped++; return; }
  if (na != nb || memcmp(a, b, (size_t)na * sizeof a[0]) != 0) {
    if (n_bad++ < 10) {
      printf("FAIL /%s/ flags %d on \"%s\": %d numbers, the reference %d\n", pat, flags, text, na, nb);
      for (i = 0; i < na && i < nb && i < 24; i++) if (a[i] != b[i]) { printf("  first difference at %d: %lld, the reference %lld\n", i, (long long)a[i], (long long)b[i]); break; }
    }
    return;
  }
  if (a[0]) n_valid++;
  n_matches += (na - 2) > 0 ? (na - 2) / (int)(4 + 2 * a[1]) : 0;
  for (i = 0; i < na; i++) mix(a[i]);
}

/* ---- the listed cases ---- */
static const char *const lpats[] = {
  "a", "ab", "a|b", "agggtaaa|tttaccct", "[cgt]gggtaaa|tttaccc[acg]", "tHa[Nt]", "A[ACT]CCC|GGG[AGT]T", "", "a*", "a?", "(a|)", "(?:a|b*)c", "x*y*",
  "^a", "^", "$", "a$", "\\bfoo\\b", "\\Boo", "\\d+", "\\D", "\\w+", "\\W", "\\s", "\\S+", ".", ".+", ".*?x", "[^a]", "[^a-c]+", "[a-c]", "[^\\n]*",
  "[é-ü]", "[^é]", "é", "É", "ß", "Σ", "σ", "ς", "[Σσ]+", "日本", "[日-本]", "😀", "[😀]", "\\u212a", "[\\u212a]", "k", "K", "[k]", "[K]", "ı", "i", "İ", "[a-z]+",
  "(?=a)", "(?=a)a", "(?!a).", "a(?=b)", "a(?!b)", "(?<=a)b", "(?<!a)b", "(?<=é)x", "(?<!\\d)\\d", "(a)\\1", "(a*)\\1b", "(a|b)+\\1", "(?:(a)|b)\\1", "(\\w)\\1",
  "\\1(a)", "(a)|\\1b", "a{2}", "a{2,}", "a{0,2}b", "(?:ab){2,3}", "a+?", "a*?b", "(a+)+b", "(?:a|ab)(?:c|bcd)", "(?:)", "(?:|a)", "()", "(^a)", "(^|b)a", "(?:^|\\s)x", "x(?:$|\\s)",
  "a|^b", "b|a$", "\\n", "^\\w+$", "[\\s\\S]", "[\\d_]+", "[\\w-]+", "[^\\W\\d]+", "(?:[^\\s]+)@", "[a-zA-Z_][a-zA-Z0-9_]*", "\\p", "[", "(", "a)", "*a", "a**", "(?<n>a)\\k<n>"
};
static const char *const ltexts[] = {
  "", "a", "b", "ab", "ba", "aab", "abc", "foo bar foo", "Foo_foo", "xxaxxbxx", "aaa", "GGCCGGGCGCGGTGGCTCACGCCTGTAATCCCAGCACTTTGG", "agggtaaaXtttaccct", "tHaN thaT tHat",
  "line one\nline two\r\nthree", "\n", "a\nb", "é", "É", "xé", "éx", "ÉÈ êë", "straße STRASSE", "Σσς", "日本語", "x日本", "😀", "a😀b😀", "K\xE2\x84\xAA k", "ıiİI",
  "12 345 6", "a1_b2", "abab", "aabb", "abcabc", "a b\tc", "  x", "x  ", "foo@bar.com baz@qux", "abcd", "ac", "aaaa", "bbbb", "\xC3\xA9\xC3\xA9", "naïve café"
};

/* ---- the random cases ---- */
static char pbuf[512];
static int pn;
static int ngroups;
static void put(const char *s) { size_t l = strlen(s); if (pn + (int)l < (int)sizeof pbuf - 8) { memcpy(pbuf + pn, s, l); pn += (int)l; } }
static const char *const atoms[] = { "a", "b", "c", "A", "B", "x", "0", "1", " ", "_", "-", "é", "É", "ß", "Σ", "σ", "日", "😀", "k", "K", "\\u212a", "ı", "İ", "\\n", "\\d", "\\w", "\\s", "\\D", "\\W", "\\S", ".",
  "[abc]", "[^abc]", "[a-c]", "[^a-c0-9]", "[é-ü]", "[^é]", "[\\d_]", "[a-zA-Z]", "[Σσ]", "[^\\n]", "[\\u212a]", "[k-m]", "[^\\w]", "[日-本]", "[x😀]", "[\\s\\S]" };
#define NATOMS ((int)(sizeof atoms / sizeof *atoms))
static void gen(int depth, int inrep);
static const char *pickq(int inrep) {                 /* a quantifier; inside a quantified group only the optional one: no exponential patterns */
  uint32_t q = rnd(12);
  if (inrep) return q == 0 ? "?" : "";
  switch (q) { case 0: return "*"; case 1: return "+"; case 2: return "?"; case 3: return "{2}"; case 4: return "{1,3}"; case 5: return "{0,2}";
    case 6: return "*?"; case 7: return "+?"; case 8: return "??"; default: return ""; }
}
static void quant(int inrep) { put(pickq(inrep)); }
static void group(const char *open, int depth, int inrep) {
  const char *q = pickq(inrep);
  int inner = inrep || (q[0] != 0 && strcmp(q, "?") != 0 && strcmp(q, "??") != 0);
  put(open); gen(depth + 1, inner); put(")"); put(q);
}
static void term(int depth, int inrep) {
  uint32_t k = rnd(depth >= 3 ? 12 : 30);
  if (k < 14) { put(atoms[rnd(NATOMS)]); quant(inrep); }
  else if (k < 18) { put(atoms[rnd(NATOMS)]); }
  else if (k == 18) put("^");
  else if (k == 19) put("$");
  else if (k == 20) put(rnd(2) ? "\\b" : "\\B");
  else if (k == 21) { ngroups++; group("(", depth, inrep); }
  else if (k == 22) group("(?:", depth, inrep);
  else if (k == 23) { put("(?="); gen(depth + 1, 1); put(")"); }
  else if (k == 24) { put("(?!"); gen(depth + 1, 1); put(")"); }
  else if (k == 25) { put("(?<="); gen(depth + 1, 1); put(")"); }
  else if (k == 26) { put("(?<!"); gen(depth + 1, 1); put(")"); }
  else if (k == 27 && ngroups > 0) { char b[16]; sprintf(b, "\\%u", 1 + rnd((uint32_t)(ngroups > 9 ? 9 : ngroups))); put(b); quant(inrep); }
  else put(atoms[rnd(NATOMS)]);
}
static void gen(int depth, int inrep) {
  int branches = 1 + (rnd(4) == 0) + (rnd(8) == 0), b;
  for (b = 0; b < branches; b++) {
    int terms = rnd(5) == 0 ? 0 : 1 + (int)rnd(4), t;
    if (b > 0) put("|");
    for (t = 0; t < terms; t++) term(depth, inrep);
  }
}
static const char *const talpha[] = { "a", "b", "c", "A", "B", "x", "0", "1", " ", "_", "-", "\n", "\r", "é", "É", "ß", "Σ", "σ", "ς", "日", "本", "😀", "k", "K", "\xE2\x84\xAA", "ı", "İ", "i", "I", "ü" };
#define NTALPHA ((int)(sizeof talpha / sizeof *talpha))

int main(int argc, char **argv) {
  size_t live0 = fic_live_objects;
  size_t i, j;
  int64_t k, ncases = argc > 1 ? atoll(argv[1]) : 400000;
  int ok = 1;
  fic_re_exhausted_hook = hook; fic_ro_exhausted_hook = hook;
  for (i = 0; i < sizeof lpats / sizeof *lpats; i++)
    for (j = 0; j < sizeof ltexts / sizeof *ltexts; j++) { int f; for (f = 0; f < 4; f++) run_case(lpats[i], f, ltexts[j]); }
  for (k = 0; k < ncases; k++) {
    char text[256]; int tl = 0, n = (int)rnd(26), t;
    pn = 0; ngroups = 0; gen(0, 0); pbuf[pn] = 0;
    for (t = 0; t < n; t++) { const char *c = talpha[rnd(NTALPHA)]; size_t l = strlen(c); memcpy(text + tl, c, l); tl += (int)l; }
    text[tl] = 0;
    run_case(pbuf, (int)rnd(4), text);
  }
  if (n_bad != 0) ok = 0;
  if (n_skipped * 100 > n_cases) { printf("FAIL %lld of %lld searches ran out of steps: the generator makes too many patterns that backtrack a lot\n", (long long)n_skipped, (long long)n_cases); ok = 0; }
  if (fic_live_objects != live0) { printf("FAIL live objects %zu, before %zu\n", fic_live_objects, live0); ok = 0; }
  if (n_valid < n_cases / 2 || n_matches < n_cases / 4) { printf("FAIL the cases are too weak: %lld valid of %lld, %lld matches\n", (long long)n_valid, (long long)n_cases, (long long)n_matches); ok = 0; }
  if (ok) printf("ok   regex: the matches of %lld searches equal those of the engine before RT-PERF2 (checksum %016llx)\n", (long long)(n_cases - n_skipped), (unsigned long long)sum);
  if (argc > 2) fprintf(stderr, "cases %lld skipped %lld valid %lld matches %lld\n", (long long)n_cases, (long long)n_skipped, (long long)n_valid, (long long)n_matches);
  return !ok;
}
