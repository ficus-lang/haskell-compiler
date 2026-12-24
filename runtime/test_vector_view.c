/* Standalone test of H22-8 (runtime/fic_vector_view.h): Vector.toWord64s, Vector.fromWord64s and Vector.countBits. Checked for every byte
   length from 0 to 70 and three capacities each: the words are the bytes in little endian order with the bytes past the length 0, also
   when the padding held garbage (a slice in place, a byte view of longer words); a unique vector is changed in place (counted builds), a
   shared one is copied and left as it was; inplace 0 (FICUS_NO_VECVIEW=1) always copies; fromWord64s clamps its length; the round trip
   gives the bytes back and the byte vector can grow again; countBits equals a bit by bit count for bytes, words, Int (negative values),
   Word16 and odd lengths, and is the same before and after a view. Counted: no object is live at the end. Built counted (-DFIC_RC
   -DFIC_STATS), without counts (the oracle: every view copies), under FIC_MT, and with TinyC (runtime/test.sh). */
#define FIC_COUNT_OBJECTS 1      /* RT-PERF2 3: this test reads fic_live_objects itself */
#include <stdio.h>
#include "fic_rt.h"
#include "fic_pool.h"
#include "fic_base.h"
#include "fic_vector.h"
#include "fic_vector_view.h"

static int failures;
#define CHECK(what, cond) do { if (!(cond)) { printf("FAIL %s\n", what); failures++; } } while (0)
#define U8(v, i) FIC_VECTOR_AT(v, uint8_t, i)
#define U64(v, i) FIC_VECTOR_AT(v, uint64_t, i)

/* the oracle (no counts) never frees: no leak report for it under ASan */
#if !defined(FIC_RC) && defined(__SANITIZE_ADDRESS__)
const char *__asan_default_options(void);
const char *__asan_default_options(void) { return "detect_leaks=0"; }
#endif

#ifdef FIC_RC
#  define COUNTED 1
#else
#  define COUNTED 0
#endif

static uint8_t byte_at(int64_t n, int64_t i) { return (uint8_t)((i * 37 + n * 11 + 5) & 255); }

static int64_t slow_bits(fic_ref v) {
  size_t nb = (size_t)FIC_VECTOR(v)->len * FIC_VECTOR(v)->esize, i;
  int64_t c = 0;
  int k;
  for (i = 0; i < nb; i++) for (k = 0; k < 8; k++) c += (FIC_VECTOR(v)->data[i] >> k) & 1;
  return c;
}

/* a unique byte vector of n bytes and capacity cap (>= n) */
static fic_ref bytes_of(int64_t n, int64_t cap) {
  fic_ref v = fic_vector_new(cap, 1, NULL);
  int64_t i;
  for (i = 0; i < n; i++) U8(v, i) = byte_at(n, i);
  FIC_VECTOR(v)->len = n;
  return v;
}

/* do the words of w hold exactly the n bytes of bytes_of(n), with 0 past them? */
static int words_ok(fic_ref w, int64_t n) {
  int64_t i;
  if (FIC_VECTOR(w)->esize != 8 || FIC_VECTOR(w)->len != (n + 7) / 8) return 0;
  for (i = 0; i < 8 * FIC_VECTOR(w)->len; i++) {
    uint8_t b = (uint8_t)(U64(w, i / 8) >> (8 * (i % 8)));
    if (b != (i < n ? byte_at(n, i) : 0)) return 0;
  }
  return 1;
}

static int bytes_ok(fic_ref v, int64_t n) {
  int64_t i;
  if (FIC_VECTOR(v)->esize != 1 || FIC_VECTOR(v)->len != n) return 0;
  for (i = 0; i < n; i++) if (U8(v, i) != byte_at(n, i)) return 0;
  return 1;
}

int main(void) {
  size_t live0 = fic_live_objects;
  int64_t n, k, i;
  int ok_u = 1, ok_s = 1, ok_off = 1, ok_bits = 1, ok_trip = 1;
  for (n = 0; n <= 70; n++) {
    for (k = 0; k < 3; k++) {
      int64_t cap = k == 0 ? n : k == 1 ? n + 3 : 2 * n + 1;
      fic_ref v = bytes_of(n, cap), w, b, s;
      int64_t bits = slow_bits(v);
      if (fic_vector_view_count_bits(v) != bits) ok_bits = 0;
      /* unique: in place when counted */
      w = fic_vector_view_words(v, 1);
      if (!words_ok(w, n) || (COUNTED && w != v) || (!COUNTED && w == v)) ok_u = 0;
      if (COUNTED && FIC_VECTOR(w)->cap != (cap + 7) / 8) ok_u = 0;
      if (fic_vector_view_count_bits(w) != bits) ok_bits = 0;
      b = fic_vector_view_bytes(n, w, 1);
      if (!bytes_ok(b, n) || (COUNTED && b != w)) ok_trip = 0;
      if (COUNTED && FIC_VECTOR(b)->cap != 8 * ((cap + 7) / 8)) ok_trip = 0;
      { uint8_t x = 99; b = fic_vector_push(&x, b, "test"); if (FIC_VECTOR(b)->len != n + 1 || U8(b, n) != 99) ok_trip = 0; }
      FIC_RC_DROP(b);
      /* shared: a copy, the original unchanged */
      v = bytes_of(n, cap);
      FIC_RC_DUP(v);
      s = fic_vector_view_words(v, 1);
      if (s == v || !words_ok(s, n) || !bytes_ok(v, n)) ok_s = 0;
      FIC_RC_DUP(s);
      b = fic_vector_view_bytes(n, s, 1);
      if (b == s || !bytes_ok(b, n) || !words_ok(s, n)) ok_s = 0;
      FIC_RC_DROP(b); FIC_RC_DROP(s); FIC_RC_DROP(v);
      /* inplace 0: always a copy */
      v = bytes_of(n, cap);
      w = fic_vector_view_words(v, 0);
      if (w == v || !words_ok(w, n)) ok_off = 0;
      b = fic_vector_view_bytes(n, w, 0);
      if (b == w || !bytes_ok(b, n)) ok_off = 0;
      FIC_RC_DROP(b);
    }
  }
  CHECK("toWord64s of a unique vector: little endian words, 0 past the bytes, in place when counted, capacity in words", ok_u);
  CHECK("fromWord64s of it: the bytes back, in place when counted; a push after it", ok_trip);
  CHECK("a shared vector: both views copy, the original unchanged", ok_s);
  CHECK("inplace 0 (FICUS_NO_VECVIEW=1): both views copy", ok_off);
  CHECK("countBits of bytes and of their words equals a bit by bit count", ok_bits);
  /* garbage in the padding: a slice in place leaves old bytes past the length; toWord64s sets them to 0 */
  {
    fic_ref v = fic_vector_new(16, 1, NULL), w;
    for (i = 0; i < 16; i++) U8(v, i) = 0xff;
    FIC_VECTOR(v)->len = 16;
    v = fic_vector_slice(0, 13, v);
    w = fic_vector_view_words(v, 1);
    CHECK("garbage past a slice: the last word's top bytes are 0", FIC_VECTOR(w)->len == 2 && U64(w, 0) == UINT64_MAX && U64(w, 1) == UINT64_C(0xffffffffff));
    CHECK("countBits after it", fic_vector_view_count_bits(w) == 13 * 8);
    FIC_RC_DROP(w);
  }
  /* garbage in the padding: the byte view of longer words, then the word view again */
  {
    fic_ref w = fic_vector_new(3, 8, NULL), b;
    U64(w, 0) = UINT64_MAX; U64(w, 1) = UINT64_MAX; U64(w, 2) = UINT64_MAX;
    FIC_VECTOR(w)->len = 3;
    b = fic_vector_view_bytes(13, w, 1);
    CHECK("fromWord64s 13 of 3 words: 13 bytes", FIC_VECTOR(b)->len == 13 && FIC_VECTOR(b)->esize == 1 && fic_vector_view_count_bits(b) == 104);
    w = fic_vector_view_words(b, 1);
    CHECK("its word view: 2 words, the top 3 bytes of the last 0", FIC_VECTOR(w)->len == 2 && U64(w, 0) == UINT64_MAX && U64(w, 1) == UINT64_C(0xffffffffff));
    FIC_RC_DROP(w);
  }
  /* fromWord64s clamps its length */
  {
    fic_ref w = fic_vector_new(2, 8, NULL), b;
    U64(w, 0) = 1; U64(w, 1) = 2;
    FIC_VECTOR(w)->len = 2;
    FIC_RC_DUP(w);
    b = fic_vector_view_bytes(100, w, 1);
    CHECK("fromWord64s 100 of 2 words: 16 bytes", FIC_VECTOR(b)->len == 16 && U8(b, 0) == 1 && U8(b, 8) == 2);
    FIC_RC_DROP(b);
    b = fic_vector_view_bytes(-5, w, 1);
    CHECK("fromWord64s -5: empty", FIC_VECTOR(b)->len == 0);
    FIC_RC_DROP(b);
  }
  /* countBits of other element types */
  {
    fic_ref v = fic_vector_new(7, 8, NULL), h = fic_vector_new(9, 2, NULL), e = fic_vector_new(0, 1, NULL), big;
    int64_t xs[7] = { 0, -1, 1, INT64_MIN, INT64_MAX, -2, 12345 };
    for (i = 0; i < 7; i++) FIC_VECTOR_AT(v, int64_t, i) = xs[i];
    FIC_VECTOR(v)->len = 7;
    for (i = 0; i < 9; i++) FIC_VECTOR_AT(h, uint16_t, i) = (uint16_t)(0xffff >> i);
    FIC_VECTOR(h)->len = 9;
    CHECK("countBits of Int: 0, -1, 1, min, max, -2, 12345", fic_vector_view_count_bits(v) == 0 + 64 + 1 + 1 + 63 + 63 + 6);
    CHECK("countBits of 9 Word16", fic_vector_view_count_bits(h) == slow_bits(h) && slow_bits(h) == 16 + 15 + 14 + 13 + 12 + 11 + 10 + 9 + 8);
    CHECK("countBits of the empty vector", fic_vector_view_count_bits(e) == 0);
    big = bytes_of(100003, 100003);
    CHECK("countBits of 100003 bytes", fic_vector_view_count_bits(big) == slow_bits(big));
    FIC_RC_DROP(v); FIC_RC_DROP(h); FIC_RC_DROP(e); FIC_RC_DROP(big);
  }
  if (failures == 0) printf("ok   toWord64s, fromWord64s, countBits\n");
#ifdef FIC_RC
  return failures != 0 || fic_live_objects != live0 || fic_shutdown() != 0;
#else
  (void)live0;
  return failures != 0;
#endif
}
