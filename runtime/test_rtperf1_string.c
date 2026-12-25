/* Standalone test of RT-PERF1 part 2: String.map over ASCII text goes byte by byte while the results are ASCII (fic_us_map for a closure,
   fic_us_map_fn for the C function of a known clone), String.reverse of ASCII text 8 bytes at a time. The oracle is a plain walk by code point:
   decode, apply, encode; reverse the code points. Compared: the bytes, the length in UTF-16 units, and the calls of the function (once for
   each character, in order). Functions: the identity, an ASCII to ASCII swap, one that turns ASCII into non-ASCII ('x' to U+00E9, 'e' to
   U+1F600: every position of every length 0 to 40 for the first, so the fast path is left at every offset) and one that turns non-ASCII into
   ASCII; texts of ASCII, of 2, 3 and 4 byte letters (surrogate pairs), a mix, views of long texts, and random ones. Counted: no object is live at
   the end. */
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

static int bad, checks;
static uint64_t seed = UINT64_C(0x9E3779B97F4A7C15);
static uint32_t rnd(void) { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return (uint32_t)(seed >> 20); }

static uint32_t calls[4096];
static int ncalls;
static uint32_t rec(uint32_t c) { if (ncalls < 4096) calls[ncalls] = c; ncalls++; return c; }

static uint32_t f_id(uint32_t c) { return rec(c); }
static uint32_t f_swap(uint32_t c) { rec(c); return c == 'A' ? 'T' : c == 'T' ? 'A' : c == 'a' ? 'z' : c; }
static uint32_t f_wide(uint32_t c) { rec(c); return c == 'x' ? 0xE9u : c; }
static uint32_t f_emoji(uint32_t c) { rec(c); return c == 'e' ? 0x1F600u : c; }
static uint32_t f_narrow(uint32_t c) { rec(c); return c >= 0x80u ? (c >= 0x10000u ? '?' : 'n') : c; }
static uint32_t f_up(uint32_t c) { rec(c); return c >= 'a' && c <= 'z' ? c - 32u : c; }

#define CLOSURE(name) \
  static fic_word entry_##name(fic_ref self, fic_word a0) { fic_word r; (void)self; r.c = f_##name(a0.c); return r; } \
  static const fic_code code_##name = { (void (*)(void))entry_##name, 1u FIC_CODE_OWN0 }; \
  static fic_clo clo_##name = { { FIC_IMMORTAL, FIC_TAG_CLOSURE, 0, 0 }, &code_##name };
CLOSURE(id) CLOSURE(swap) CLOSURE(wide) CLOSURE(emoji) CLOSURE(narrow) CLOSURE(up)

/* the oracle */
static int64_t decode(const char *d, int64_t n, uint32_t *cp) {
  const unsigned char *p = (const unsigned char *)d, *end = p + n;
  int64_t k = 0;
  while (p < end) cp[k++] = fic_us_get(&p);
  return k;
}
static int64_t encode(const uint32_t *cp, int64_t k, char *o) {
  int64_t i, n = 0;
  for (i = 0; i < k; i++) n += fic_us_put(o + n, cp[i]);
  return n;
}
static int64_t units_of(const uint32_t *cp, int64_t k) { int64_t i, u = 0; for (i = 0; i < k; i++) u += cp[i] >= 0x10000u ? 2 : 1; return u; }

typedef uint32_t (*fn_t)(uint32_t);

static void check_map(const char *name, fn_t fn, fic_ref clo, fic_ref s) {
  static uint32_t cp[8192], out[8192], seen[8192];
  static char want[4 * 8192];
  int64_t k = decode(FIC_STR(s)->data, FIC_STR(s)->len, cp), i, wn, nseen;
  int viafn;
  for (i = 0; i < k; i++) { ncalls = 0; out[i] = fn(cp[i]); }
  for (i = 0; i < k; i++) seen[i] = cp[i];
  nseen = k;
  wn = 0;
  for (i = 0; i < k; i++) out[i] = fn(cp[i]);                       /* the results, made apart from the calls under test */
  wn = encode(out, k, want);
  for (viafn = 0; viafn < 2; viafn++) {
    fic_ref r;
    int64_t j;
    ncalls = 0;
    r = viafn ? fic_us_map_fn(fn, s) : fic_us_map(clo, s);
    checks++;
    if (FIC_STR(r)->len != wn || memcmp(FIC_STR(r)->data, want, (size_t)wn) != 0) { bad = 1; printf("FAIL map %s (%s): the text differs\n", name, viafn ? "fn" : "closure"); }
    else if (FIC_STR(r)->units != units_of(out, k)) { bad = 1; printf("FAIL map %s (%s): %lld units, expected %lld\n", name, viafn ? "fn" : "closure", (long long)FIC_STR(r)->units, (long long)units_of(out, k)); }
    if (ncalls != nseen) { bad = 1; printf("FAIL map %s (%s): %d calls for %lld characters\n", name, viafn ? "fn" : "closure", ncalls, (long long)nseen); }
    else for (j = 0; j < nseen; j++) if (calls[j] != seen[j]) { bad = 1; printf("FAIL map %s (%s): call %lld got U+%04X, expected U+%04X\n", name, viafn ? "fn" : "closure", (long long)j, (unsigned)calls[j], (unsigned)seen[j]); break; }
    fic_drop(r);
  }
}

static void check_reverse(fic_ref s) {
  static uint32_t cp[8192], rv[8192];
  static char want[4 * 8192];
  int64_t k = decode(FIC_STR(s)->data, FIC_STR(s)->len, cp), i, wn;
  fic_ref r;
  for (i = 0; i < k; i++) rv[i] = cp[k - 1 - i];
  wn = encode(rv, k, want);
  r = fic_us_reverse(s);
  checks++;
  if (FIC_STR(r)->len != wn || memcmp(FIC_STR(r)->data, want, (size_t)wn) != 0) { bad = 1; printf("FAIL reverse: the text differs (len %lld)\n", (long long)FIC_STR(s)->len); }
  else if (FIC_STR(r)->units != FIC_STR(s)->units) { bad = 1; printf("FAIL reverse: units\n"); }
  fic_drop(r);
}

static void all(fic_ref s) {
  check_map("id", f_id, &clo_id.h, s);
  check_map("swap", f_swap, &clo_swap.h, s);
  check_map("wide", f_wide, &clo_wide.h, s);
  check_map("emoji", f_emoji, &clo_emoji.h, s);
  check_map("narrow", f_narrow, &clo_narrow.h, s);
  check_map("up", f_up, &clo_up.h, s);
  check_reverse(s);
}

static const char *const letters[] = { "a", "Z", "x", "e", "T", "\xC3\xA9", "\xCE\xB1", "\xE2\x82\xAC", "\xE4\xB8\xAD", "\xF0\x9F\x98\x80", "\xF0\x9D\x84\x9E", " ", "\n", "7" };
#define NL ((int)(sizeof letters / sizeof letters[0]))

int main(void) {
  static char buf[16384];
  int len, pos, t, i;
  fic_ref s;
  for (len = 0; len <= 40; len++) {                      /* ASCII texts of every length, with x or e at every position, and without */
    for (pos = -1; pos < len; pos++) {
      for (i = 0; i < len; i++) buf[i] = (char)('a' + (i * 7 + len) % 23);
      if (pos >= 0) { buf[pos] = 'x'; if (pos + 1 < len) buf[pos + 1] = 'e'; }
      if (len > 1) { buf[0] = 'A'; buf[len - 1] = 'T'; }
      s = fic_str_new(buf, len); all(s); fic_drop(s);
    }
  }
  for (t = 0; t < 30000; t++) {                          /* random texts of letters of every width */
    int n = (int)(rnd() % 60), o = 0;
    while (n-- > 0) { const char *l = letters[rnd() % NL]; size_t m = strlen(l); memcpy(buf + o, l, m); o += (int)m; }
    s = fic_str_new(buf, o); all(s); fic_drop(s);
  }
  for (t = 0; t < 2000; t++) {                           /* ASCII texts of up to 300 bytes, a letter of another width near the end now and then */
    int n = (int)(rnd() % 300), o = 0;
    while (n-- > 0) { buf[o++] = (char)(' ' + rnd() % 90); }
    if (rnd() % 3 == 0) { const char *l = letters[5 + rnd() % 6]; size_t m = strlen(l); memcpy(buf + o, l, m); o += (int)m; }
    s = fic_str_new(buf, o); all(s); fic_drop(s);
  }
  {                                                      /* views: a suffix of a long ASCII text and of a long text with letters */
    int o = 0;
    fic_ref v;
    for (i = 0; i < 400; i++) buf[o++] = (char)('a' + i % 26);
    s = fic_str_new(buf, o);
    v = fic_us_slice(100, 400, s); all(v); fic_drop(v);
    v = fic_us_slice(3, 399, s); all(v); fic_drop(v);
    fic_drop(s);
    o = 0;
    for (i = 0; i < 100; i++) { memcpy(buf + o, "ab\xC3\xA9", 4); o += 4; }
    s = fic_str_new(buf, o);
    v = fic_us_slice(150, 300, s); all(v); fic_drop(v);
    fic_drop(s);
  }
  fic_us_release();
  if (!bad) printf("ok   %d maps and reversals equal a walk by code point (bytes, units, calls once each in order)\n", checks);
  return bad != 0 || fic_shutdown() != 0;
}
