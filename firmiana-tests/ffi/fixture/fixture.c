/* firmiana-tests/ffi/fixture/fixture.c: the shim of the FFI cases (FFI-a1, docs/FFI-DESIGN.md FFI-D12). One file, no dependencies
   beyond libc; compiled with -Wall -Wextra -Werror against runtime/fmn_ffi.h. Every function is pure (FFI-D4). */
#define _POSIX_C_SOURCE 200809L   /* FFI-e2: pthreads and nanosleep with -std=c99 */
#include "fmn_ffi.h"
#include "fmn_ports_api.h"     /* after fmn_ffi.h on purpose: either order compiles (run.py also checks the other order) */
#include <float.h>
#include <math.h>
#include <string.h>

/* Int */
int64_t fx_add(int64_t a, int64_t b) { return (int64_t)((uint64_t)a + (uint64_t)b); }   /* wraps, as Firmiana Int */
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

/* STR-3: the runtime's strings do end in a NUL after their text, views too; and the argument given back as a new String */
int fx_ends_nul(const char *p, size_t n) { return strlen(p) == n; }
fmn_str fx_self(const char *p, size_t n) { return fmn_ffi_string(p, n); }

/* String results */
fmn_str fx_repeat(const char *p, size_t n, int64_t k) {
  char buf[4096]; size_t len = 0; int64_t i;
  if (k < 0) k = 0;
  for (i = 0; i < k && len + n <= sizeof buf; i++) { memcpy(buf + len, p, n); len += n; }
  return fmn_ffi_string(buf, len);
}
fmn_str fx_rev_bytes(const char *p, size_t n) {   /* reverses bytes: a multi byte character becomes invalid UTF-8 */
  char buf[4096]; size_t i;
  if (n > sizeof buf) n = sizeof buf;
  for (i = 0; i < n; i++) buf[i] = p[n - 1 - i];
  return fmn_ffi_string(buf, n);
}
fmn_str fx_bad(int64_t which) {
  static const char *const s[] = { "a\xff" "b", "\xe2\x82", "\xed\xa0\x80", "\xf4\x90\x80\x80", "\xc0\xaf", "ok\xe2\x82\xac" };
  static const size_t n[] = { 3, 2, 3, 4, 2, 5 };
  int64_t i = which < 0 ? 0 : which > 5 ? 5 : which;
  return fmn_ffi_string(s[i], n[i]);
}
/* F1 (FFI-a1 review): 3 byte bad prefixes (truncated 4 byte sequences) keep the byte count, so they must still be repaired */
fmn_str fx_bad3(int64_t which) {
  static const char *const s[] = { "\xf0\x90\x80", "\xf0\x90\x80" "A", "\xf0\x9f\x98\xf0\x9f\x98z" };
  static const size_t n[] = { 3, 4, 7 };
  int64_t i = which < 0 ? 0 : which > 2 ? 2 : which;
  return fmn_ffi_string(s[i], n[i]);
}
fmn_str fx_empty(int64_t k) { (void)k; return fmn_ffi_string("", 0); }
fmn_str fx_show(int64_t x) { char b[32]; int n = 0; uint64_t u = x < 0 ? (uint64_t)0 - (uint64_t)x : (uint64_t)x; char t[24]; int m = 0;
  do { t[m++] = (char)('0' + u % 10); u /= 10; } while (u);
  if (x < 0) b[n++] = '-';
  while (m) b[n++] = t[--m];
  return fmn_ffi_string(b, (size_t)n);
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
int64_t fx_check(int64_t x) { if (x < 0) fmn_ffi_crash("fx_check: negative argument"); return x; }

/* FFI-e1 (FFI-D6): synchronous extern tasks: int f(args..., V *ok, E *err), 0 = succeed; no ok for (), no err for Never.
   These have effects (a counter, stdout), as a task may. */
#include <stdio.h>
static int64_t fx_counter;
int fx_t_div(int64_t a, int64_t b, int64_t *ok, int64_t *err) {
  if (b == 0) { *err = 22; return 1; }
  *ok = a / b; return 0;
}
int fx_t_greet(const char *p, size_t n, fmn_str *ok, fmn_str *err) {
  char buf[80];
  if (n == 0) { *err = fmn_ffi_string("empty name", 10); return 1; }
  if (n > 60) n = 60;
  memcpy(buf, "hello ", 6); memcpy(buf + 6, p, n);
  *ok = fmn_ffi_string(buf, n + 6); return 0;
}
int fx_t_tick(int64_t *ok) { *ok = ++fx_counter; return 0; }                       /* Task Never Int, no arguments */
int fx_t_say(const char *p, size_t n) { fwrite(p, 1, n, stdout); fputc('\n', stdout); return 0; }   /* String -> Task Never () */
int fx_t_check(double x, int *ok, uint32_t *err) { if (x < 0) { *err = 'N'; return 1; } *ok = x > 1.0; return 0; }   /* Task Char Bool */
int fx_t_broken(int64_t x, int64_t *ok) { *ok = x; return 1; }                     /* fails although its error type is Never */
int fx_t_nostr(int64_t x, fmn_str *ok) { (void)x; (void)ok; return 0; }            /* succeeds without setting its String */
/* FFI-D7: a synchronous extern that sends to a port (the debug check ends the program); weak, so that programs without ports link */
extern int fmn_port_send(const char *port, struct fmn_hdr *v) __attribute__((weak));     /* fmn_hv of fmn_ports_api.h, not fmn_str */
int fx_t_reenter(int64_t x, int64_t *ok) {
  if (fmn_port_send) fmn_port_send("inn", NULL);
  *ok = x; return 0;
}

/* FFI-b (docs/FFI-DESIGN.md FFI-D2, FFI-D3): Vector arguments (const T *, size_t views) and results (fmn_ffi_vector_alloc), tuple
   results (out pointers) and Maybe results (int return, 0 = Just). */

/* each element kind as an argument: the count, the sum and the first and last elements, as an Int (bits of the view) */
#define FX_VSUM(NAME, T) \
  int64_t NAME(const T *d, size_t n) { \
    uint64_t s = (uint64_t)n * 1000000u; size_t i; \
    for (i = 0; i < n; i++) s += (uint64_t)(int64_t)d[i]; \
    return (int64_t)s; }
FX_VSUM(fx_vsum_i8, int8_t)
FX_VSUM(fx_vsum_i16, int16_t)
FX_VSUM(fx_vsum_i32, int32_t)
FX_VSUM(fx_vsum_i64, int64_t)
FX_VSUM(fx_vsum_u8, uint8_t)
FX_VSUM(fx_vsum_u16, uint16_t)
FX_VSUM(fx_vsum_u32, uint32_t)
double fx_vsum_f32(const float *d, size_t n) { double s = (double)n * 1000000.0; size_t i; for (i = 0; i < n; i++) s += d[i]; return s; }
double fx_vsum_f64(const double *d, size_t n) { double s = (double)n * 1000000.0; size_t i; for (i = 0; i < n; i++) s += d[i]; return s; }
uint64_t fx_vxor_u64(const uint64_t *d, size_t n) { uint64_t s = n; size_t i; for (i = 0; i < n; i++) s ^= d[i]; return s; }
/* two views and scalars in one call: k * (a . b) + length of the label */
int64_t fx_vdot(int64_t k, const int64_t *a, size_t na, const char *p, size_t np, const int64_t *b, size_t nb) {
  int64_t s = 0; size_t i; (void)p;
  for (i = 0; i < na && i < nb; i++) s += a[i] * b[i];
  return k * s + (int64_t)np;
}
int64_t fx_vlen_mix(const uint8_t *a, size_t na, const int16_t *b, size_t nb, const float *c, size_t nc) {
  return (a && b && c) ? (int64_t)(na * 10000 + nb * 100 + nc) : -1;   /* never NULL, also when empty */
}

/* each element kind as a result: n elements of a pattern that reaches both ends of the type */
#define FX_VMK(NAME, T, K, EXPR) \
  fmn_ffi_vec NAME(int64_t n) { \
    void *p; fmn_ffi_vec v = fmn_ffi_vector_alloc(K, (size_t)n, &p); T *d = (T *)p; int64_t i; \
    for (i = 0; i < n; i++) d[i] = (T)(EXPR); \
    return v; }
FX_VMK(fx_vmk_i8, int8_t, FMN_EL_I8, i % 2 ? -128 + i : 127 - i)
FX_VMK(fx_vmk_i16, int16_t, FMN_EL_I16, i % 2 ? -32768 + i : 32767 - i)
FX_VMK(fx_vmk_i32, int32_t, FMN_EL_I32, i % 2 ? INT32_MIN + i : INT32_MAX - i)
FX_VMK(fx_vmk_i64, int64_t, FMN_EL_I64, i % 2 ? INT64_MIN + i : INT64_MAX - i)
FX_VMK(fx_vmk_u8, uint8_t, FMN_EL_U8, i % 2 ? i : 255 - i)
FX_VMK(fx_vmk_u16, uint16_t, FMN_EL_U16, i % 2 ? i : 65535 - i)
FX_VMK(fx_vmk_u32, uint32_t, FMN_EL_U32, i % 2 ? (uint32_t)i : UINT32_MAX - (uint32_t)i)
FX_VMK(fx_vmk_u64, uint64_t, FMN_EL_U64, i % 2 ? (uint64_t)i : UINT64_MAX - (uint64_t)i)
FX_VMK(fx_vmk_f32, float, FMN_EL_F32, i % 2 ? -1.0f / (float)(1 << i) : 16777216.0f + 2.0f * (float)i)
FX_VMK(fx_vmk_f64, double, FMN_EL_F64, i % 2 ? -0.1 * (double)i : 1e300 / (double)(i + 1))

/* Word8 both ways through staging: the byte sum and the reverse */
int64_t fx_u8_sum(const uint8_t *d, size_t n) { int64_t s = 0; size_t i; for (i = 0; i < n; i++) s += d[i]; return s; }
fmn_ffi_vec fx_u8_rev(const uint8_t *d, size_t n) {
  void *p; fmn_ffi_vec v = fmn_ffi_vector_alloc(FMN_EL_U8, n, &p); uint8_t *o = (uint8_t *)p; size_t i;
  for (i = 0; i < n; i++) o[i] = d[n - 1 - i];
  return v;
}
/* Int16 both ways: each element negated (saturating -32768) */
fmn_ffi_vec fx_i16_neg(const int16_t *d, size_t n) {
  void *p; fmn_ffi_vec v = fmn_ffi_vector_alloc(FMN_EL_I16, n, &p); int16_t *o = (int16_t *)p; size_t i;
  for (i = 0; i < n; i++) o[i] = d[i] == INT16_MIN ? INT16_MAX : (int16_t)-d[i];
  return v;
}

/* tuple results */
void fx_divmod(int64_t a, int64_t b, int64_t *q, int64_t *r) { *q = b ? a / b : 0; *r = b ? a % b : 0; }
void fx_split(const char *p, size_t n, fmn_str *head, int *empty, uint32_t *first) {
  *empty = n == 0; *first = n ? (uint32_t)(unsigned char)p[0] : 0x110000u;   /* repaired to U+FFFD */
  *head = fmn_ffi_string(p, n > 3 ? 3 : n);
}
void fx_stats(const double *d, size_t n, double *mean, float *lo, fmn_ffi_vec *sq) {
  void *p; double *o; size_t i; double s = 0; float m = INFINITY;
  *sq = fmn_ffi_vector_alloc(FMN_EL_F64, n, &p); o = (double *)p;
  for (i = 0; i < n; i++) { s += d[i]; if ((float)d[i] < m) m = (float)d[i]; o[i] = d[i] * d[i]; }
  *mean = n ? s / (double)n : 0.0; *lo = m;
}
void fx_bytes2(int64_t n, fmn_ffi_vec *a, uint8_t *w) {
  void *p; uint8_t *o; int64_t i;
  *a = fmn_ffi_vector_alloc(FMN_EL_U16, (size_t)n, &p); o = (uint8_t *)p;
  for (i = 0; i < n; i++) { uint16_t x = (uint16_t)(i * 4097); memcpy(o + 2 * i, &x, 2); }
  *w = (uint8_t)(n * 3);
}

/* Maybe results */
int fx_safediv(int64_t a, int64_t b, int64_t *q) { if (b == 0) return 1; *q = a / b; return 0; }
int fx_find(const char *p, size_t n, uint32_t c, fmn_str *rest) {
  size_t i; for (i = 0; i < n; i++) if ((unsigned char)p[i] == c) { *rest = fmn_ffi_string(p + i, n - i); return 0; }
  return 1;
}
int fx_halves(const float *d, size_t n, fmn_ffi_vec *out) {
  void *p; float *o; size_t i;
  if (n % 2) return 7;
  *out = fmn_ffi_vector_alloc(FMN_EL_F32, n / 2, &p); o = (float *)p;
  for (i = 0; i < n / 2; i++) o[i] = d[2 * i] + d[2 * i + 1];
  return 0;
}
int fx_isodd(int64_t x, int *b) { if (x < 0) return 1; *b = (int)(x % 2) * 5; return 0; }        /* any non zero is True */
int fx_word(int64_t x, uint64_t *w) { if (x < 0) return 1; *w = UINT64_MAX - (uint64_t)x; return 0; }
/* builds a vector, then reports Nothing anyway (the generated code releases it) */
int fx_sloppy(int64_t n, fmn_ffi_vec *out) { void *p; *out = fmn_ffi_vector_alloc(FMN_EL_I32, (size_t)n, &p); memset(p, 0, (size_t)n * 4); return 1; }

/* misuse, each ends the program */
fmn_ffi_vec fx_wrong_kind(int64_t n) { void *p; fmn_ffi_vec v = fmn_ffi_vector_alloc(FMN_EL_U8, (size_t)n, &p); memset(p, 1, (size_t)n); return v; }
void fx_twice(int64_t n, fmn_ffi_vec *a, fmn_ffi_vec *b) { void *p; *a = fmn_ffi_vector_alloc(FMN_EL_I64, (size_t)n, &p); memset(p, 0, (size_t)n * 8); *b = *a; }
void fx_noset(int64_t n, int64_t *a, fmn_str *s) { *a = n; (void)s; }

/* IO-d (docs/FFI-DESIGN.md FFI-D2's Bytes row): elm/bytes Bytes arguments (const uint8_t *, size_t views) and results (fmn_ffi_bytes) */
int64_t fx_bsum(const uint8_t *p, size_t n) { int64_t s = 0; size_t i; for (i = 0; i < n; i++) s += p[i]; return s; }
fmn_ffi_bytes_t fx_brev(const uint8_t *p, size_t n) {
  uint8_t buf[64]; size_t i;
  if (n > sizeof buf) fmn_ffi_crash("fx_brev: at most 64 bytes");
  for (i = 0; i < n; i++) buf[i] = p[n - 1 - i];
  return fmn_ffi_bytes(buf, n);
}
fmn_ffi_bytes_t fx_bfrom(const char *s, size_t n) { return fmn_ffi_bytes((const uint8_t *)s, n); }     /* String -> Bytes, the UTF-8 */
int64_t fx_bat(const uint8_t *p, size_t n, int64_t i) { return i >= 0 && (size_t)i < n ? p[i] : -1; }   /* Bytes -> Int -> Int */
/* Bytes -> Task String Bytes: the bytes twice; fails on empty bytes */
int fx_t_btwice(const uint8_t *p, size_t n, fmn_ffi_bytes_t *ok, fmn_str *err) {
  uint8_t buf[128];
  if (n == 0) { *err = fmn_ffi_string("no bytes", 8); return 1; }
  if (n > 64) n = 64;
  memcpy(buf, p, n); memcpy(buf + n, p, n);
  *ok = fmn_ffi_bytes(buf, 2 * n); return 0;
}

/* FFI-e2 (FFI-D6, FFI-D7): asynchronous extern tasks. Not in WASM modules (refused there; WASI has no threads). */
#ifndef __wasi__
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

/* weak, so that programs without an asynchronous extern task link (they never call these shims) */
#pragma weak fmn_ffi_succeed
#pragma weak fmn_ffi_succeed_int
#pragma weak fmn_ffi_succeed_string
#pragma weak fmn_ffi_succeed_bytes
#pragma weak fmn_ffi_fail_int
#pragma weak fmn_ffi_fail_float
#pragma weak fmn_ffi_fail_string
#pragma weak fmn_ffi_on_cancel
#pragma weak fmn_ffi_no_hold

static void fx_sleep_ms(int ms) { struct timespec t; t.tv_sec = ms / 1000; t.tv_nsec = (long)(ms % 1000) * 1000000L; nanosleep(&t, NULL); }
static void fx_spawn(void *(*fn)(void *), void *arg) {
  pthread_t t;
  if (pthread_create(&t, NULL, fn, arg) != 0) abort();
  pthread_detach(t);
}

/* finished at once: the return code, as the synchronous form (Int -> Task String Int) */
int fx_a_now(int64_t x, int64_t *ok, fmn_str *err, fmn_ffi_pending pt) {
  (void)pt;
  if (x < 0) { *err = fmn_ffi_string("negative", 8); return 1; }
  *ok = x * 2; return 0;
}
/* completed through the token inside the start call, on the loop thread (String -> Task Never String) */
int fx_a_self(const char *p, size_t n, fmn_str *ok, fmn_ffi_pending pt) { (void)ok; fmn_ffi_succeed_string(pt, p, n); return FMN_FFI_PENDING; }

/* finished later on the loop thread: kept, then completed by fx_t_flush, newest first, an odd one fails (Int -> Task Int Int) */
static fmn_ffi_pending fx_q[64]; static int64_t fx_qv[64]; static int fx_qn;
int fx_a_later(int64_t x, int64_t *ok, int64_t *err, fmn_ffi_pending pt) {
  (void)ok; (void)err;
  fx_q[fx_qn] = pt; fx_qv[fx_qn++] = x;
  return FMN_FFI_PENDING;
}
int fx_t_flush(int64_t *ok) {
  int k = fx_qn;
  while (fx_qn > 0) {
    fx_qn--;
    if (fx_qv[fx_qn] % 2 != 0) fmn_ffi_fail_int(fx_q[fx_qn], -fx_qv[fx_qn]); else fmn_ffi_succeed_int(fx_q[fx_qn], fx_qv[fx_qn] * 10);
  }
  *ok = k; return 0;
}

/* finished from a host thread after ms: one job per call */
typedef struct { fmn_ffi_pending pt; int ms, what; int64_t i; double d; char s[64]; size_t n; } fx_job;
enum { FX_STR, FX_STR_FAIL, FX_INT, FX_FLOAT_FAIL, FX_UNIT, FX_BYTES };
static void *fx_job_run(void *a) {
  fx_job *j = (fx_job *)a;
  fx_sleep_ms(j->ms);
  switch (j->what) {
  case FX_STR: fmn_ffi_succeed_string(j->pt, j->s, j->n); break;
  case FX_STR_FAIL: fmn_ffi_fail_string(j->pt, j->s, j->n); break;
  case FX_INT: fmn_ffi_succeed_int(j->pt, j->i); break;
  case FX_FLOAT_FAIL: fmn_ffi_fail_float(j->pt, j->d); break;
  case FX_UNIT: fmn_ffi_succeed(j->pt); break;
  case FX_BYTES: fmn_ffi_succeed_bytes(j->pt, (const uint8_t *)j->s, j->n); break;
  }
  free(j);
  return NULL;
}
static int fx_job_start(fmn_ffi_pending pt, int ms, int what, int64_t i, double d, const char *p, size_t n) {
  fx_job *j = (fx_job *)calloc(1, sizeof *j);
  if (j == NULL) abort();
  j->pt = pt; j->ms = ms; j->what = what; j->i = i; j->d = d;
  j->n = n < sizeof j->s ? n : sizeof j->s;
  if (p != NULL) memcpy(j->s, p, j->n);        /* the argument is borrowed for the call only: copied before the thread starts */
  fx_spawn(fx_job_run, j);
  return FMN_FFI_PENDING;
}
/* String -> Int -> Task String String: "<s>!" after ms, or fails with "no <s>" when s starts with 'x' */
int fx_a_echo(const char *p, size_t n, int64_t ms, fmn_str *ok, fmn_str *err, fmn_ffi_pending pt) {
  char b[64];
  size_t k = n < 60 ? n : 60;
  (void)ok; (void)err;
  if (k > 0 && p[0] == 'x') { memcpy(b, "no ", 3); memcpy(b + 3, p, k); return fx_job_start(pt, (int)ms, FX_STR_FAIL, 0, 0, b, k + 3); }
  memcpy(b, p, k); b[k] = '!';
  return fx_job_start(pt, (int)ms, FX_STR, 0, 0, b, k + 1);
}
int fx_a_bool(int64_t x, int *ok, fmn_ffi_pending pt) { (void)ok; return fx_job_start(pt, 1, FX_INT, x, 0, NULL, 0); }          /* Int -> Task Never Bool */
int fx_a_char(int64_t x, uint32_t *ok, fmn_ffi_pending pt) { (void)ok; return fx_job_start(pt, 1, FX_INT, x, 0, NULL, 0); }     /* Int -> Task Never Char */
int fx_a_word8(int64_t x, uint8_t *ok, fmn_ffi_pending pt) { (void)ok; return fx_job_start(pt, 1, FX_INT, x, 0, NULL, 0); }     /* Int -> Task Never Word8 */
int fx_a_unit(double x, double *err, fmn_ffi_pending pt) {                                                                       /* Float -> Task Float () */
  (void)err;
  return x < 0 ? fx_job_start(pt, 1, FX_FLOAT_FAIL, 0, x * 2, NULL, 0) : fx_job_start(pt, 1, FX_UNIT, 0, 0, NULL, 0);
}
int fx_a_bytes(const char *p, size_t n, fmn_ffi_bytes_t *ok, fmn_ffi_pending pt) { (void)ok; return fx_job_start(pt, 1, FX_BYTES, 0, 0, p, n); }   /* String -> Task Never Bytes */

/* many pending at once: every start keeps its token; the n-th start makes a thread that completes all, the last first, with i*i */
static fmn_ffi_pending *fx_many_pt; static int64_t *fx_many_v; static int64_t fx_many_k, fx_many_n;
static void *fx_many_run(void *a) {
  int64_t i;
  (void)a;
  for (i = fx_many_n - 1; i >= 0; i--) fmn_ffi_succeed_int(fx_many_pt[i], fx_many_v[i] * fx_many_v[i]);
  free(fx_many_pt); free(fx_many_v);
  return NULL;
}
int fx_a_many(int64_t x, int64_t n, int64_t *ok, fmn_ffi_pending pt) {          /* Int -> Int -> Task Never Int */
  (void)ok;
  if (fx_many_pt == NULL) {
    fx_many_n = n; fx_many_k = 0;
    fx_many_pt = (fmn_ffi_pending *)malloc((size_t)n * sizeof *fx_many_pt); fx_many_v = (int64_t *)malloc((size_t)n * sizeof *fx_many_v);
    if (fx_many_pt == NULL || fx_many_v == NULL) abort();
  }
  fx_many_pt[fx_many_k] = pt; fx_many_v[fx_many_k++] = x;
  if (fx_many_k == fx_many_n) fx_spawn(fx_many_run, NULL);
  return FMN_FFI_PENDING;
}

/* kill before completion: the cancel is counted; fx_t_late completes the cancelled token from a host thread (joined before it
   returns, so the completion is posted when the program goes on: the loop ignores it) */
static int fx_cancels; static fmn_ffi_pending fx_held;
static void fx_on_cancel(fmn_ffi_pending pt, void *env) { (void)env; if (pt == fx_held) fx_cancels++; else fx_cancels += 100; }
int fx_a_hold(int64_t x, int64_t *ok, fmn_ffi_pending pt) {                       /* Int -> Task Never Int */
  (void)x; (void)ok;
  fx_held = pt;
  fmn_ffi_on_cancel(pt, fx_on_cancel, NULL);
  return FMN_FFI_PENDING;
}
int fx_t_cancels(int64_t *ok) { *ok = fx_cancels; return 0; }                    /* Task Never Int */
static void *fx_late_run(void *a) { (void)a; fmn_ffi_succeed_int(fx_held, 99); return NULL; }
int fx_t_late(void) {                                                             /* Task Never () */
  pthread_t t;
  if (pthread_create(&t, NULL, fx_late_run, NULL) != 0) abort();
  pthread_join(t, NULL);
  return 0;
}

/* a token completed twice (debug builds refuse it), and completed with the wrong class */
int fx_a_twice(int64_t x, int64_t *ok, fmn_ffi_pending pt) { (void)ok; fmn_ffi_succeed_int(pt, x); fmn_ffi_succeed_int(pt, x + 1); return FMN_FFI_PENDING; }
int fx_a_wrong(int64_t x, int64_t *ok, fmn_ffi_pending pt) { (void)x; (void)ok; fmn_ffi_succeed_string(pt, "s", 1); return FMN_FFI_PENDING; }

/* re-entrancy (FFI-D7): a start that sends to a port, and a host thread that sends to a port */
int fx_a_reenter(int64_t x, int64_t *ok, fmn_ffi_pending pt) { (void)pt; if (fmn_port_send) fmn_port_send("inn", NULL); *ok = x; return 0; }
static void *fx_send_run(void *a) { (void)a; if (fmn_port_send) fmn_port_send("inn", NULL); return NULL; }
int fx_a_thread_send(int64_t x, int64_t *ok, fmn_ffi_pending pt) { (void)x; (void)ok; (void)pt; fx_spawn(fx_send_run, NULL); return FMN_FFI_PENDING; }
/* T1c-3 (RN1): pure externs that call a host entry; run by a Concurrent process on a worker the debug check ends the program */
int64_t fx_p_send(int64_t x) { if (fmn_port_send) fmn_port_send("inn", NULL); return x; }
int64_t fx_p_cancel(int64_t x) { if (fmn_ffi_on_cancel) fmn_ffi_on_cancel((fmn_ffi_pending)x, NULL, NULL); return x; }
/* R2 #4: a host thread calls a value builder (the non-atomic allocator): debug builds end the program */
static void *fx_build_run(void *a) { (void)a; (void)fmn_ffi_string("x", 1); return NULL; }
int fx_a_thread_build(int64_t x, int64_t *ok, fmn_ffi_pending pt) { (void)x; (void)ok; (void)pt; fx_spawn(fx_build_run, NULL); return FMN_FFI_PENDING; }

/* a gate: the waiter's thread completes with x + 100 once fx_t_open runs (a Concurrent ticker opens it after its ticks) */
static pthread_mutex_t fx_gate_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fx_gate_cv = PTHREAD_COND_INITIALIZER;
static int fx_gate_open;
typedef struct { fmn_ffi_pending pt; int64_t x; } fx_gate_job;
static void *fx_gate_run(void *a) {
  fx_gate_job *j = (fx_gate_job *)a;
  pthread_mutex_lock(&fx_gate_mu);
  while (!fx_gate_open) pthread_cond_wait(&fx_gate_cv, &fx_gate_mu);
  pthread_mutex_unlock(&fx_gate_mu);
  fmn_ffi_succeed_int(j->pt, j->x + 100);
  free(j);
  return NULL;
}
int fx_a_gate(int64_t x, int64_t *ok, fmn_ffi_pending pt) {                       /* Int -> Task Never Int */
  fx_gate_job *j = (fx_gate_job *)malloc(sizeof *j);
  (void)ok;
  if (j == NULL) abort();
  j->pt = pt; j->x = x;
  fx_spawn(fx_gate_run, j);
  return FMN_FFI_PENDING;
}
/* FFI-hold: the gate's waiter declares that it waits on the program (fmn_ffi_no_hold), so FMN_TIME does not hold the virtual clock for
   it. _free: from the start call (loop thread), twice. _free_t: from the host thread, before it waits, and again after it completed
   the token (a stale token: harmless). Without FMN_TIME the call does nothing. */
int fx_a_gate_free(int64_t x, int64_t *ok, fmn_ffi_pending pt) {                  /* Int -> Task Never Int */
  fmn_ffi_no_hold(pt); fmn_ffi_no_hold(pt);
  return fx_a_gate(x, ok, pt);
}
static void *fx_gate_free_run(void *a) {
  fx_gate_job *j = (fx_gate_job *)a;
  fmn_ffi_pending pt = j->pt;
  fmn_ffi_no_hold(pt);
  fx_gate_run(a);
  fmn_ffi_no_hold(pt);
  return NULL;
}
int fx_a_gate_free_t(int64_t x, int64_t *ok, fmn_ffi_pending pt) {                /* Int -> Task Never Int */
  fx_gate_job *j = (fx_gate_job *)malloc(sizeof *j);
  (void)ok;
  if (j == NULL) abort();
  j->pt = pt; j->x = x;
  fx_spawn(fx_gate_free_run, j);
  return FMN_FFI_PENDING;
}
int fx_t_open(void) {                                                             /* Task Never () */
  pthread_mutex_lock(&fx_gate_mu); fx_gate_open = 1; pthread_cond_broadcast(&fx_gate_cv); pthread_mutex_unlock(&fx_gate_mu);
  return 0;
}
#endif
