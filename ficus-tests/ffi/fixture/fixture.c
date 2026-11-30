/* ficus-tests/ffi/fixture/fixture.c: the shim of the FFI cases (FFI-a1, docs/FFI-DESIGN.md FFI-D12). One file, no dependencies
   beyond libc; compiled with -Wall -Wextra -Werror against runtime/fic_ffi.h. Every function is pure (FFI-D4). */
#include "fic_ffi.h"
#include <float.h>
#include <math.h>
#include <string.h>

/* Int */
int64_t fx_add(int64_t a, int64_t b) { return (int64_t)((uint64_t)a + (uint64_t)b); }   /* wraps, as Ficus Int */
int64_t fx_mul3(int64_t a, int64_t b, int64_t c) { return (int64_t)((uint64_t)a * (uint64_t)b * (uint64_t)c); }
int64_t fx_sub(int64_t a, int64_t b) { return (int64_t)((uint64_t)a - (uint64_t)b); }

/* Float */
double fx_fid(double x) { return x; }
int fx_signbit(double x) { return signbit(x) != 0; }
double fx_hypot(double a, double b) { return sqrt(a * a + b * b); }
double fx_nan(int64_t k) { (void)k; return NAN; }

/* sized integers and Float32: each argument arrives in its own width */
int64_t fx_i8_widen(int8_t x) { return x; }
int64_t fx_u8_widen(uint8_t x) { return x; }
int64_t fx_i16_widen(int16_t x) { return x; }
int64_t fx_u16_widen(uint16_t x) { return x; }
int64_t fx_i32_widen(int32_t x) { return x; }
int64_t fx_u32_widen(uint32_t x) { return (int64_t)x; }
uint8_t fx_u8_of(int64_t x) { return (uint8_t)x; }                   /* 300 -> 44 */
int8_t fx_i8_of(int64_t x) { return (int8_t)(uint8_t)x; }            /* 200 -> -56 */
uint64_t fx_u64_max(int64_t k) { (void)k; return UINT64_MAX; }
uint64_t fx_u64_half(uint64_t x) { return x / 2; }
int32_t fx_i32_neg(int32_t x) { return -x; }
float fx_f32_third(float x) { return x / 3.0f; }
double fx_f32_widen(float x) { return (double)x; }
uint32_t fx_u32_mix(uint32_t a, uint16_t b, uint8_t c) { return a ^ ((uint32_t)b << 8) ^ c; }

/* Bool: arguments are 0 or 1; any non zero result is True */
int fx_is_even(int64_t x) { return x % 2 == 0; }
int fx_raw(int64_t x) { return (int)x; }
int64_t fx_bool_int(int b) { return b; }
int fx_xor(int a, int b) { return a != b; }

/* Char: code points; a result that is not a scalar value is repaired to U+FFFD */
uint32_t fx_next(uint32_t c) { return c + 1; }
uint32_t fx_cp(int64_t x) { return (uint32_t)x; }
int64_t fx_code(uint32_t c) { return c; }

/* String arguments: UTF-8 bytes and their count, borrowed, not NUL terminated */
int64_t fx_bytes(const char *p, size_t n) { (void)p; return (int64_t)n; }
int64_t fx_count(const char *p, size_t n, uint32_t c) {   /* ASCII c only */
  int64_t k = 0; size_t i;
  for (i = 0; i < n; i++) if ((unsigned char)p[i] == c) k++;
  return k;
}
int fx_same(const char *a, size_t na, const char *b, size_t nb) { return na == nb && memcmp(a, b, na) == 0; }

/* String results */
fic_str fx_repeat(const char *p, size_t n, int64_t k) {
  char buf[4096]; size_t len = 0; int64_t i;
  if (k < 0) k = 0;
  for (i = 0; i < k && len + n <= sizeof buf; i++) { memcpy(buf + len, p, n); len += n; }
  return fic_ffi_string(buf, len);
}
fic_str fx_rev_bytes(const char *p, size_t n) {   /* reverses bytes: a multi byte character becomes invalid UTF-8 */
  char buf[4096]; size_t i;
  if (n > sizeof buf) n = sizeof buf;
  for (i = 0; i < n; i++) buf[i] = p[n - 1 - i];
  return fic_ffi_string(buf, n);
}
fic_str fx_bad(int64_t which) {
  static const char *const s[] = { "a\xff" "b", "\xe2\x82", "\xed\xa0\x80", "\xf4\x90\x80\x80", "\xc0\xaf", "ok\xe2\x82\xac" };
  static const size_t n[] = { 3, 2, 3, 4, 2, 5 };
  int64_t i = which < 0 ? 0 : which > 5 ? 5 : which;
  return fic_ffi_string(s[i], n[i]);
}
/* F1 (FFI-a1 review): 3 byte bad prefixes (truncated 4 byte sequences) keep the byte count, so they must still be repaired */
fic_str fx_bad3(int64_t which) {
  static const char *const s[] = { "\xf0\x90\x80", "\xf0\x90\x80" "A", "\xf0\x9f\x98\xf0\x9f\x98z" };
  static const size_t n[] = { 3, 4, 7 };
  int64_t i = which < 0 ? 0 : which > 2 ? 2 : which;
  return fic_ffi_string(s[i], n[i]);
}
fic_str fx_empty(int64_t k) { (void)k; return fic_ffi_string("", 0); }
fic_str fx_show(int64_t x) { char b[32]; int n = 0; uint64_t u = x < 0 ? (uint64_t)0 - (uint64_t)x : (uint64_t)x; char t[24]; int m = 0;
  do { t[m++] = (char)('0' + u % 10); u /= 10; } while (u);
  if (x < 0) b[n++] = '-';
  while (m) b[n++] = t[--m];
  return fic_ffi_string(b, (size_t)n);
}

/* scalar edges (ffi-scalar-edge): k = 0 gives the minimum, otherwise the maximum; *_id pass a value through an argument and a result */
int8_t fx_i8_edge(int64_t k) { return k ? INT8_MAX : INT8_MIN; }
uint8_t fx_u8_edge(int64_t k) { return k ? UINT8_MAX : 0; }
int16_t fx_i16_edge(int64_t k) { return k ? INT16_MAX : INT16_MIN; }
uint16_t fx_u16_edge(int64_t k) { return k ? UINT16_MAX : 0; }
int32_t fx_i32_edge(int64_t k) { return k ? INT32_MAX : INT32_MIN; }
uint32_t fx_u32_edge(int64_t k) { return k ? UINT32_MAX : 0; }
uint64_t fx_u64_edge(int64_t k) { return k ? UINT64_MAX : 0; }
int64_t fx_i64_edge(int64_t k) { return k ? INT64_MAX : INT64_MIN; }
int8_t fx_i8_id(int8_t x) { return x; }
uint8_t fx_u8_id(uint8_t x) { return x; }
int16_t fx_i16_id(int16_t x) { return x; }
uint16_t fx_u16_id(uint16_t x) { return x; }
int32_t fx_i32_id(int32_t x) { return x; }
uint32_t fx_u32_id(uint32_t x) { return x; }
uint64_t fx_u64_id(uint64_t x) { return x; }
int64_t fx_i64_id(int64_t x) { return x; }
/* Float edges: 0 NaN, 1 -0.0, 2 Infinity, 3 -Infinity, 4 the largest finite, 5 the smallest subnormal */
double fx_f_edge(int64_t k) {
  switch (k) { case 0: return NAN; case 1: return -0.0; case 2: return INFINITY; case 3: return -INFINITY; case 4: return DBL_MAX; default: return DBL_MIN * DBL_EPSILON; }
}
float fx_f32_edge(int64_t k) {
  switch (k) { case 0: return NAN; case 1: return -0.0f; case 2: return INFINITY; case 3: return -INFINITY; case 4: return FLT_MAX; default: return FLT_MIN * FLT_EPSILON; }
}
float fx_f32_id(float x) { return x; }

/* an impossible state */
int64_t fx_check(int64_t x) { if (x < 0) fic_ffi_crash("fx_check: negative argument"); return x; }

/* FFI-e1 (FFI-D6): synchronous extern tasks: int f(args..., V *ok, E *err), 0 = succeed; no ok for (), no err for Never.
   These have effects (a counter, stdout), as a task may. */
#include <stdio.h>
static int64_t fx_counter;
int fx_t_div(int64_t a, int64_t b, int64_t *ok, int64_t *err) {
  if (b == 0) { *err = 22; return 1; }
  *ok = a / b; return 0;
}
int fx_t_greet(const char *p, size_t n, fic_str *ok, fic_str *err) {
  char buf[80];
  if (n == 0) { *err = fic_ffi_string("empty name", 10); return 1; }
  if (n > 60) n = 60;
  memcpy(buf, "hello ", 6); memcpy(buf + 6, p, n);
  *ok = fic_ffi_string(buf, n + 6); return 0;
}
int fx_t_tick(int64_t *ok) { *ok = ++fx_counter; return 0; }                       /* Task Never Int, no arguments */
int fx_t_say(const char *p, size_t n) { fwrite(p, 1, n, stdout); fputc('\n', stdout); return 0; }   /* String -> Task Never () */
int fx_t_check(double x, int *ok, uint32_t *err) { if (x < 0) { *err = 'N'; return 1; } *ok = x > 1.0; return 0; }   /* Task Char Bool */
int fx_t_broken(int64_t x, int64_t *ok) { *ok = x; return 1; }                     /* fails although its error type is Never */
int fx_t_nostr(int64_t x, fic_str *ok) { (void)x; (void)ok; return 0; }            /* succeeds without setting its String */
/* FFI-D7: a synchronous extern that sends to a port (the debug check ends the program); weak, so that programs without ports link */
extern int fic_port_send(const char *port, fic_str v) __attribute__((weak));
int fx_t_reenter(int64_t x, int64_t *ok) {
  if (fic_port_send) fic_port_send("inn", NULL);
  *ok = x; return 0;
}
