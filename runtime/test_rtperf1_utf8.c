/* Standalone test of RT-PERF1 part 1: the UTF-8 check of input goes over ASCII 8 bytes at a time (fic_ffi_ascii_run, fic_ffi_utf8_bad,
   fic_ffi_string) and a string built from bytes that were just checked is not checked again (fic_ffi_string_valid). The oracle is the byte
   by byte walk of fic_ffi_utf8_at that the runtime had before. Compared: the offset of the first bad sequence of fic_ffi_utf8_bad, and the
   text fic_ffi_string makes (bad sequences repaired to U+FFFD), for a bad byte, a cut sequence, an overlong form and a surrogate at every
   offset 0 to 40 (before, at and after every 8 byte step), for every start address modulo 8, for lengths 0 to 40, and for 200000 texts
   made of random pieces: runs of ASCII of 0 to 20 bytes, valid letters of 2, 3 and 4 bytes, and bad bytes. Counted (-DFIC_RC): no object is live at the end. */
#include <stdio.h>
#include "fic_rt.h"
#include "fic_pool.h"
#include "fic_base.h"
#include "fic_string.h"
#include "fic_ffi_impl.h"

static int bad;
static uint64_t seed = UINT64_C(88172645463325252);
static uint32_t rnd(void) { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return (uint32_t)(seed >> 20); }

/* the walk of before RT-PERF1 */
static int64_t old_bad(const unsigned char *p, size_t n) {
  size_t i = 0, k, b;
  while (i < n) { k = fic_ffi_utf8_at(p + i, n - i, &b); if (k == 0) return (int64_t)i; i += k; }
  return -1;
}
static size_t old_repair(const unsigned char *p, size_t n, unsigned char *out) {
  size_t i = 0, o = 0, k, b;
  while (i < n) {
    k = fic_ffi_utf8_at(p + i, n - i, &b);
    if (k) { memcpy(out + o, p + i, k); o += k; i += k; }
    else { out[o++] = 0xEF; out[o++] = 0xBF; out[o++] = 0xBD; i += b; }
  }
  return o;
}

static int cases;
static void one(const unsigned char *p, size_t n, const char *what) {
  static unsigned char want[4 * 4096];
  size_t wn;
  int64_t a = old_bad(p, n), b = fic_ffi_utf8_bad((const char *)p, n);
  fic_ref s;
  cases++;
  if (a != b) { printf("FAIL %s: n %zu: bad offset %ld, expected %ld\n", what, n, (long)b, (long)a); bad = 1; return; }
  wn = old_repair(p, n, want);
  s = fic_ffi_string((const char *)p, n);
  if ((size_t)FIC_STR(s)->len != wn || memcmp(FIC_STR(s)->data, want, wn) != 0) { printf("FAIL %s: n %zu: repaired text differs\n", what, n); bad = 1; }
  if (a < 0) {                                        /* checked: the unchecked builder must give the same string */
    fic_ref t = fic_ffi_string_valid((const char *)p, n);
    if (FIC_STR(t)->len != FIC_STR(s)->len || FIC_STR(t)->units != FIC_STR(s)->units || memcmp(FIC_STR(t)->data, FIC_STR(s)->data, (size_t)FIC_STR(s)->len) != 0) {
      printf("FAIL %s: n %zu: fic_ffi_string_valid differs\n", what, n); bad = 1; }
    FIC_RC_DROP(t);
  }
  FIC_RC_DROP(s);
}

int main(void) {
  static const unsigned char junk[][4] = { { 0xFF, 0, 0, 0 }, { 0xE2, 0x82, 0, 0 }, { 0xC0, 0xAF, 0, 0 }, { 0xED, 0xA0, 0x80, 0 }, { 0x80, 0, 0, 0 },
                                           { 0xF4, 0x90, 0x80, 0x80 }, { 0xC3, 0x28, 0, 0 } };
  static const size_t junklen[] = { 1, 2, 2, 3, 1, 4, 2 };
  static const unsigned char valid[][4] = { { 0xC3, 0xA9, 0, 0 }, { 0xE2, 0x82, 0xAC, 0 }, { 0xF0, 0x9F, 0x98, 0x80 }, { 0x7F, 0, 0, 0 } };
  static const size_t validlen[] = { 2, 3, 4, 1 };
  unsigned char buf[8 + 4 * 4096];
  size_t k, j, len, off, t, n;
  for (off = 0; off < 8; off++)                                                  /* every start address modulo 8 */
    for (k = 0; k <= 40; k++)                                                    /* the offset of the bad sequence */
      for (j = 0; j < 7; j++)
        for (len = 0; len <= 8; len += 4) {                                      /* and ASCII after it: none, 4, 8 */
          unsigned char *p = buf + off;
          n = 0;
          memset(p, 'a', k); n = k;
          memcpy(p + n, junk[j], junklen[j]); n += junklen[j];
          memset(p + n, 'z', len); n += len;
          one(p, n, "junk");
          if (junklen[j] > 1) { one(p, k + junklen[j], "cut at the end"); }
        }
  for (off = 0; off < 8; off++)                                                  /* valid texts of every length: ASCII run, then a letter, then ASCII */
    for (k = 0; k <= 40; k++)
      for (j = 0; j < 4; j++) {
        unsigned char *p = buf + off;
        n = 0;
        memset(p, 'a', k); n = k;
        memcpy(p + n, valid[j], validlen[j]); n += validlen[j];
        memset(p + n, 'b', 16 - (k % 16)); n += 16 - (k % 16);
        one(p, n, "valid");
        one(p, n - 1, "valid, shortened");                                       /* may cut the letter's last byte or end in ASCII */
      }
  for (t = 0; t < 200000; t++) {                                                 /* random pieces */
    unsigned char *p = buf + (rnd() & 7);
    size_t pieces = rnd() % 12;
    n = 0;
    while (pieces-- && n < 4000) {
      unsigned r = rnd() % 10;
      if (r < 4) { size_t m = rnd() % 21; memset(p + n, 'a' + (int)(rnd() % 20), m); n += m; }
      else if (r < 8) { unsigned v = rnd() % 4; memcpy(p + n, valid[v], validlen[v]); n += validlen[v]; }
      else { unsigned v = rnd() % 7; memcpy(p + n, junk[v], junklen[v]); n += junklen[v]; }
    }
    one(p, n, "random");
  }
  if (!bad) printf("ok   %d texts: first bad offset and repaired text equal the byte by byte walk\n", cases);
  return bad != 0 || fic_shutdown() != 0;
}
