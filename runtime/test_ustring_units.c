/* Standalone test of the cached length in UTF-16 units (STR-1, STR-2): fic_us_slice and fic_us_uncons store the count they know (to -
   from, n less the units of the character) and do not count again, so every result is compared with a count of its bytes, and with the
   bytes of a plain scan; also fic_us_cons, which puts the halves of no character together again. Texts of one, two,
   three and four byte characters and a mix, below and above the 48 bytes where the position cache starts; every slice of the short
   ones, the slices at both ends of the long ones, and uncons down to the empty string. Built as a counted program: no object is live
   at the end. */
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

static const uint32_t chars[5][4] = {
  { 0x61u, 0x0u, 0x7Fu, 0x7Au },                  /* one byte, with U+0000 and the last one */
  { 0x80u, 0xE9u, 0x7FFu, 0x3B1u },               /* two bytes, the first and the last */
  { 0x800u, 0x4E2Du, 0xFFFFu, 0x20ACu },          /* three bytes */
  { 0x10000u, 0x1F600u, 0x10FFFFu, 0x1D11Eu },    /* four bytes */
  { 0x61u, 0xE9u, 0x4E2Du, 0x1F600u }             /* one of each */
};

static int bad;

/* the byte offset of the index u by a plain scan; *half: u is the second unit of the character that starts there */
static int64_t scan(fic_ref s, int64_t u, int *half) {
  const unsigned char *d = (const unsigned char *)FIC_STR(s)->data, *p = d, *q = d;
  *half = 0;
  while (u > 0) { p = q; u -= fic_us_get(&q) >= 0x10000u ? 2 : 1; }
  if (u < 0) { *half = 1; return (int64_t)(p - d); }
  return (int64_t)(q - d);
}

static void check(const char *what, int kind, fic_ref r, fic_ref s, int64_t from, int64_t to) {
  int hf, ht, ok;
  int64_t bf = scan(s, from, &hf), bt = scan(s, to, &ht), k = 0;
  const char *d = FIC_STR(r)->data;
  if (from >= to) { bf = bt; hf = ht = 0; }
  if (hf) bf += 4;
  ok = FIC_STR(r)->units == to - from && fic_str_units_of(d, FIC_STR(r)->len) == to - from && FIC_STR(r)->len == bt - bf + 3 * (hf + ht);
  if (ok && hf) { ok = memcmp(d, "\xEF\xBF\xBD", 3) == 0; k = 3; }
  ok = ok && memcmp(d + k, FIC_STR(s)->data + bf, (size_t)(bt - bf)) == 0;
  if (ok && ht) ok = memcmp(d + k + (bt - bf), "\xEF\xBF\xBD", 3) == 0;
  if (!ok || d[FIC_STR(r)->len] != 0) { bad++; printf("FAIL %s kind %d from %lld to %lld\n", what, kind, (long long)from, (long long)to); }
}

static void slice(int kind, fic_ref s, int64_t from, int64_t to) {
  fic_ref r = fic_us_slice(from, to, s);
  check("slice", kind, r, s, from, to);
  fic_drop(r);
}

/* the count of eight bytes at a time against the rule, at every start and for lengths around the block of 255 words */
static void count(void) {
  static const int64_t around[] = { 0, 16, 2040, 4080 };
  char buf[4200];
  int64_t i, n, c;
  int kind, start, a;
  for (kind = 0; kind < 5; kind++) {
    char *o = buf;
    for (i = 0; o < buf + 4190; i++) o += fic_us_put(o, chars[kind][i % 4]);
    for (start = 0; start < 9; start++) for (a = 0; a < 4; a++) for (n = around[a] - (a > 0 ? 9 : 0); n < around[a] + 10; n++) {
      c = 0;
      for (i = 0; i < n; i++) { unsigned char b = (unsigned char)buf[start + i]; if ((b & 0xC0u) != 0x80u) c += b >= 0xF0u ? 2 : 1; }
      if (fic_str_units_of(buf + start, n) != c) { bad++; printf("FAIL count kind %d start %d length %lld\n", kind, start, (long long)n); }
    }
  }
}

int main(void) {
  static const int64_t sizes[] = { 0, 1, 2, 5, 17, 200 };
  int kind, si;
  for (kind = 0; kind < 5; kind++) {
    for (si = 0; si < 6; si++) {
      int64_t count = sizes[si], n, i, j, k = 0, at = 0;
      char buf[801];
      char *o = buf;
      fic_ref s, t;
      for (i = 0; i < count; i++) o += fic_us_put(o, chars[kind][i % 4]);
      s = fic_str_new(buf, (int64_t)(o - buf));
      n = FIC_STR(s)->units;
      if (count <= 17) { for (i = 0; i <= n; i++) for (j = i; j <= n; j++) slice(kind, s, i, j); }
      else for (i = 0; i <= n; i++) { slice(kind, s, 0, i); slice(kind, s, i, n); }
      { fic_ref r = fic_us_slice(-1, n + 5, s); check("last", kind, r, s, n > 0 ? n - 1 : 0, n); fic_drop(r); }      /* String.right 1, clamped */
      { fic_ref r = fic_us_slice(0, -1, s); check("but last", kind, r, s, 0, n > 0 ? n - 1 : 0); fic_drop(r); }      /* String.dropRight 1 */
      t = s; fic_dup(t);
      for (;;) {
        uint32_t c = 0;
        fic_ref rest = NULL;
        if (!fic_us_uncons(t, &c, &rest)) break;
        if (c != chars[kind][k % 4]) { bad++; printf("FAIL uncons character %lld kind %d\n", (long long)k, kind); }
        k++; at += c >= 0x10000u ? 2 : 1;
        check("uncons", kind, rest, s, at, n);
        { fic_ref back = fic_us_cons(c, rest); if (!fic_str_eq(back, t) || FIC_STR(back)->units != FIC_STR(t)->units) { bad++; printf("FAIL cons\n"); } fic_drop(back); }
        fic_drop(t);
        t = rest;
      }
      if (k != count || at != n) { bad++; printf("FAIL uncons kind %d gives %lld of %lld\n", kind, (long long)k, (long long)count); }
      fic_drop(t); fic_drop(s);
    }
  }
  count();
  fic_us_release();
  printf("%s\n", bad == 0 ? "ok   the cached length of slice and uncons" : "FAIL the cached length of slice and uncons");
  return bad != 0 || fic_shutdown() != 0;
}
