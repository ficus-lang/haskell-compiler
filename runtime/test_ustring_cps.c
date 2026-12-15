/* Standalone test of the cached code point count (STR-1): fic_us_slice and fic_us_uncons store the count they know (to - from, n - 1)
   and do not count again, so every result is compared with a count of its bytes, and with the bytes of a plain scan. Texts of one, two,
   three and four byte characters and a mix, below and above the 48 bytes where the position cache starts; every slice of the short
   ones, the slices at both ends of the long ones, and uncons down to the empty string. Built as a counted program: no object is live
   at the end. */
#include <stdio.h>
#include "fic_rt.h"
#include "fic_base.h"
#include "fic_string.h"
#include "fic_num.h"
#include "fic_format.h"
#include "fic_closure.h"
#include "fic_case.h"
#include "fic_ustring.h"

static const uint32_t chars[5][4] = {
  { 0x61u, 0x0u, 0x7Fu, 0x7Au },                  /* one byte, with U+0000 and the last one */
  { 0x80u, 0xE9u, 0x7FFu, 0x3B1u },               /* two bytes, the first and the last */
  { 0x800u, 0x4E2Du, 0xFFFFu, 0x20ACu },          /* three bytes */
  { 0x10000u, 0x1F600u, 0x10FFFFu, 0x1D11Eu },    /* four bytes */
  { 0x61u, 0xE9u, 0x4E2Du, 0x1F600u }             /* one of each */
};

static int bad;

/* bytes [bf, bt) of s hold the code points [from, to): the plain scan */
static int64_t scan(fic_ref s, int64_t cp) {
  const unsigned char *d = (const unsigned char *)FIC_STR(s)->data, *p = d;
  while (cp-- > 0) fic_us_get(&p);
  return (int64_t)(p - d);
}

static void check(const char *what, int kind, fic_ref r, fic_ref s, int64_t from, int64_t to) {
  int64_t bf = scan(s, from), bt = scan(s, to);
  if (FIC_STR(r)->cps != to - from || fic_str_cps_of(FIC_STR(r)->data, FIC_STR(r)->len) != to - from || FIC_STR(r)->len != bt - bf
      || memcmp(FIC_STR(r)->data, FIC_STR(s)->data + bf, (size_t)(bt - bf)) != 0 || FIC_STR(r)->data[bt - bf] != 0) {
    bad++; printf("FAIL %s kind %d from %lld to %lld\n", what, kind, (long long)from, (long long)to);
  }
}

static void slice(int kind, fic_ref s, int64_t from, int64_t to) {
  fic_ref r = fic_us_slice(from, to, s);
  check("slice", kind, r, s, from, to);
  fic_drop(r);
}

int main(void) {
  static const int64_t sizes[] = { 0, 1, 2, 5, 17, 200 };
  int kind, si;
  for (kind = 0; kind < 5; kind++) {
    for (si = 0; si < 6; si++) {
      int64_t n = sizes[si], i, j, k = 0;
      char buf[801];
      char *o = buf;
      fic_ref s, t;
      for (i = 0; i < n; i++) o += fic_us_put(o, chars[kind][i % 4]);
      s = fic_str_new(buf, (int64_t)(o - buf));
      if (n <= 17) { for (i = 0; i <= n; i++) for (j = i; j <= n; j++) slice(kind, s, i, j); }
      else for (i = 0; i <= n; i++) { slice(kind, s, 0, i); slice(kind, s, i, n); }
      { fic_ref r = fic_us_slice(-1, n + 5, s); check("last", kind, r, s, n > 0 ? n - 1 : 0, n); fic_drop(r); }      /* String.right 1, clamped */
      { fic_ref r = fic_us_slice(0, -1, s); check("but last", kind, r, s, 0, n > 0 ? n - 1 : 0); fic_drop(r); }      /* String.dropRight 1 */
      t = s; fic_dup(t);
      for (;;) {
        uint32_t c = 0;
        fic_ref rest = NULL;
        if (!fic_us_uncons(t, &c, &rest)) break;
        if (c != chars[kind][k % 4]) { bad++; printf("FAIL uncons character %lld kind %d\n", (long long)k, kind); }
        k++;
        check("uncons", kind, rest, s, k, n);
        fic_drop(t);
        t = rest;
      }
      if (k != n) { bad++; printf("FAIL uncons kind %d gives %lld of %lld\n", kind, (long long)k, (long long)n); }
      fic_drop(t); fic_drop(s);
    }
  }
  fic_us_release();
  printf("%s\n", bad == 0 ? "ok   the cached count of slice and uncons" : "FAIL the cached count of slice and uncons");
  return bad != 0 || fic_shutdown() != 0;
}
