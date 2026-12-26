/* Standalone test of the offset functions of fmn_ustring.h (FIX2 step 3): fmn_us_slice and fmn_us_indexes against the model
   below, which has no position cache: it writes the text out in UTF-16, cuts the units and reads them back, with U+FFFD for a half that is
   left alone (STR-2). On random UTF-8 strings (ASCII, two, three and four byte
   characters), with the indices in random order (so every seek direction of the cache is used: from the start, from the cache forwards
   and backwards, from the end), in and out of range, negative, for ASCII and for non ASCII strings. As a counted program (-DFMN_RC
   -DFMN_STATS) the cache holds a count and no object is live at the end (this test is built only that way: every object is dropped). */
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


static uint64_t rng = 88172645463325252ull;
static uint64_t next(void) { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return rng; }

/* the units of s */
static uint16_t *units_of(fmn_ref s, int64_t *n) {
  const unsigned char *p = (const unsigned char *)FMN_STR(s)->data, *end = p + FMN_STR(s)->len;
  uint16_t *u = (uint16_t *)malloc(((size_t)FMN_STR(s)->len + 1) * sizeof(uint16_t));
  int64_t k = 0;
  while (p < end) {
    uint32_t c = fmn_us_get(&p);
    if (c < 0x10000u) u[k++] = (uint16_t)c;
    else { u[k++] = (uint16_t)(0xD800u + ((c - 0x10000u) >> 10)); u[k++] = (uint16_t)(0xDC00u + ((c - 0x10000u) & 0x3FFu)); }
  }
  *n = k;
  return u;
}

/* the model: JavaScript's slice on the units */
static fmn_ref model_slice(int64_t from, int64_t to, fmn_ref s) {
  int64_t n, i;
  uint16_t *u = units_of(s, &n);
  char *buf, *o;
  fmn_ref r;
  if (from < 0) { from += n; if (from < 0) from = 0; } else if (from > n) from = n;
  if (to < 0) { to += n; if (to < 0) to = 0; } else if (to > n) to = n;
  if (to < from) to = from;
  o = buf = (char *)malloc((size_t)(to - from) * 3 + 1);
  for (i = from; i < to; i++) {
    uint32_t c = u[i];
    if (c >= 0xD800u && c < 0xDC00u && i + 1 < to) { c = 0x10000u + ((c - 0xD800u) << 10) + (u[i + 1] - 0xDC00u); i++; }
    else if (c >= 0xD800u && c < 0xE000u) c = 0xFFFDu;
    o += fmn_us_put(o, c);
  }
  r = fmn_str_new(buf, (int64_t)(o - buf));
  if (FMN_STR(r)->units != to - from) printf("FAIL model units\n");
  free(buf); free(u);
  return r;
}

static fmn_ref random_string(int64_t n, int kind) {      /* kind 0: ASCII, 1: mixed, 2: only multi byte */
  char *buf = (char *)malloc((size_t)n * 4 + 1), *o = buf;
  int64_t i;
  fmn_ref r;
  for (i = 0; i < n; i++) {
    uint32_t c;
    int k = kind == 0 ? 0 : kind == 2 ? 1 + (int)(next() % 3) : (int)(next() % 4);
    if (k == 0) c = 0x61u + (uint32_t)(next() % 3);                                            /* a b c: matches are frequent */
    else if (k == 1) c = 0xE0u + (uint32_t)(next() % 0x20u);                                  /* two bytes */
    else if (k == 2) c = 0x4E00u + (uint32_t)(next() % 0x40u);                                /* three bytes */
    else c = 0x1F600u + (uint32_t)(next() % 0x20u);                                           /* four bytes */
    o += fmn_us_put(o, c);
  }
  r = fmn_str_new(buf, (int64_t)(o - buf));
  free(buf);
  return r;
}

static int same(fmn_ref a, fmn_ref b) { return FMN_STR(a)->len == FMN_STR(b)->len && FMN_STR(a)->units == FMN_STR(b)->units && memcmp(FMN_STR(a)->data, FMN_STR(b)->data, (size_t)FMN_STR(a)->len) == 0; }

static fmn_ref model_indexes(fmn_ref sub, fmn_ref s) {      /* the plain version: the index of each match by a count from the start */
  int64_t sl = FMN_STR(sub)->len, hl = FMN_STR(s)->len, i = 0, n = 0, k;
  int64_t *at = (int64_t *)malloc((size_t)(hl + 1) * sizeof(int64_t));
  fmn_ref list = fmn_nil();
  const char *p;
  if (sl < 1) { free(at); return list; }
  while ((p = fmn_us_memmem(FMN_STR(s)->data, hl, FMN_STR(sub)->data, sl, i)) != NULL) { at[n++] = (int64_t)(p - FMN_STR(s)->data); i = at[n - 1] + sl; }
  for (k = n - 1; k >= 0; k--) {
    fmn_us_icell *c = (fmn_us_icell *)fmn_alloc(sizeof(fmn_us_icell), 1u, 1);
    c->f0 = fmn_str_units_of(FMN_STR(s)->data, at[k]); c->f1 = list; list = &c->h;
  }
  free(at);
  return list;
}
static int same_list(fmn_ref a, fmn_ref b) {
  while (a->tag != 0u && b->tag != 0u) { if (((fmn_us_icell *)a)->f0 != ((fmn_us_icell *)b)->f0) return 0; a = ((fmn_us_icell *)a)->f1; b = ((fmn_us_icell *)b)->f1; }
  return a->tag == 0u && b->tag == 0u;
}

int main(void) {
  int kind, round, bad = 0;
  for (kind = 0; kind < 3; kind++) {
    int64_t sizes[] = { 0, 1, 2, 3, 7, 40, 300 };
    int si;
    for (si = 0; si < 7; si++) {
      fmn_ref s = random_string(sizes[si], kind);
      int64_t n = FMN_STR(s)->units;
      for (round = 0; round < 400; round++) {
        int64_t from = (int64_t)(next() % (uint64_t)(2 * n + 5)) - n - 2, to;
        fmn_ref a, b;
        to = (int64_t)(next() % (uint64_t)(2 * n + 5)) - n - 2;
        if (round % 4 == 0) { from = (int64_t)(next() % (uint64_t)(n + 1)); to = from + (int64_t)(next() % 4); }       /* short slices: the left to right walk */
        a = fmn_us_slice(from, to, s); b = model_slice(from, to, s);
        if (!same(a, b)) { bad++; printf("FAIL slice kind %d size %lld from %lld to %lld\n", kind, (long long)sizes[si], (long long)from, (long long)to); }
        fmn_drop(a); fmn_drop(b);
      }
      /* a left to right walk with a cache, then a jump back and a jump to the end */
      { int64_t i; for (i = 0; i + 1 <= n; i += 1) { fmn_ref a = fmn_us_slice(i, i + 1, s), b = model_slice(i, i + 1, s); if (!same(a, b)) { bad++; printf("FAIL walk %lld\n", (long long)i); } fmn_drop(a); fmn_drop(b); } }
      { int64_t i; for (i = n; i > 0; i--) { fmn_ref a = fmn_us_slice(i - 1, i, s), b = model_slice(i - 1, i, s); if (!same(a, b)) { bad++; printf("FAIL back walk %lld\n", (long long)i); } fmn_drop(a); fmn_drop(b); } }
      /* the offsets themselves: that of each index is a character boundary and increases, except at the second unit of a character of four
         bytes, which has the offset of the first and *half */
      { int64_t i, last = -1, units; uint16_t *u = units_of(s, &units); for (i = 0; i <= n; i++) {
          int half, want = i < n && u[i] >= 0xDC00u && u[i] < 0xE000u; int64_t b = fmn_us_at(s, i, &half);
          if (half != want || (want ? b != last : b <= last) || ((unsigned char)FMN_STR(s)->data[b] & 0xC0u) == 0x80u) { bad++; printf("FAIL offset\n"); }
          last = b;
        } free(u); }
      { int pi; for (pi = 0; pi < 6; pi++) {
          int64_t sublen = (int64_t)(next() % 3) + (pi == 0 ? 0 : 1);       /* (the order of evaluation of arguments is not defined: one call each) */
          int subkind = kind == 0 ? 0 : (int)(next() % 3);
          fmn_ref sub = random_string(sublen, subkind);
          fmn_ref x = fmn_us_indexes(sub, s), y = model_indexes(sub, s);
          if (!same_list(x, y)) { bad++; printf("FAIL indexes kind %d size %lld\n", kind, (long long)sizes[si]); }
          fmn_drop(x); fmn_drop(y); fmn_drop(sub);
        } }
      fmn_drop(s);
    }
  }
  fmn_us_release();
  printf("%s\n", bad == 0 ? "ok   ustring offsets against the plain scan" : "FAIL ustring offsets");
  printf("%s\n", fmn_us_cs == NULL ? "ok   cache released" : "FAIL cache not released");
  printf("%d bad\n", bad);
  return bad != 0 || fmn_shutdown() != 0;
}
