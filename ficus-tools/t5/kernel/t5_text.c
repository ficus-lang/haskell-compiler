/* The C side of the text and byte kernels (Compiler.String, Kernel.ByteString, ...): what Ficus has no primitive for. All of
   it is pure (runtime/fic_ffi.h): arguments are borrowed, results are new. Indices are clamped, so no call reads outside.
   A String is valid UTF-8: the slices that could cut a character are repaired by fic_ffi_string. */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE                       /* memmem */
#endif
#include <stdlib.h>
#include <string.h>
#include "fic_ffi.h"

static void clamp(int64_t *from, int64_t *to, size_t n) {
  if (*from < 0) *from = 0;
  if (*to > (int64_t)n) *to = (int64_t)n;
  if (*to < *from) *to = *from;
}

static int64_t sign(int c) { return c < 0 ? -1 : c > 0 ? 1 : 0; }

/* memcmp, then the length */
static int64_t lexical(const void *a, size_t n, const void *b, size_t m) {
  size_t k = n < m ? n : m;
  int c = k ? memcmp(a, b, k) : 0;
  return c ? sign(c) : n < m ? -1 : n > m;
}


/* ---- String ---- */

int64_t t5_text_size(const char *a, size_t n) { (void)a; return (int64_t)n; }

/* the order of names: the length in bytes, then memcmp (Bytes.compareFast) */
int64_t t5_text_compare_fast(const char *a, size_t n, const char *b, size_t m) {
  return n != m ? (n < m ? -1 : 1) : n ? sign(memcmp(a, b, n)) : 0;
}

int64_t t5_text_compare_lexical(const char *a, size_t n, const char *b, size_t m) { return lexical(a, n, b, m); }

/* a byte, -1 outside */
int64_t t5_text_byte(const char *a, size_t n, int64_t i) { return i < 0 || i >= (int64_t)n ? -1 : (int64_t)(unsigned char)a[i]; }

/* the first place of a byte from an index on, -1 if there is none */
int64_t t5_text_find(const char *a, size_t n, int64_t from, int64_t byte) {
  const char *p;
  if (from < 0) from = 0;
  if (from >= (int64_t)n) return -1;
  p = (const char *)memchr(a + from, (int)(byte & 255), n - (size_t)from);
  return p ? (int64_t)(p - a) : -1;
}

fic_str t5_text_slice(const char *a, size_t n, int64_t from, int64_t to) {
  clamp(&from, &to, n);
  return fic_ffi_string(a + from, (size_t)(to - from));
}

/* every `before` becomes `after`; both are ASCII */
fic_str t5_text_replace(const char *a, size_t n, int64_t before, int64_t after) {
  size_t i;
  char *b;
  fic_str r;
  if (n == 0 || !memchr(a, (int)(before & 255), n)) return fic_ffi_string(a, n);
  b = (char *)malloc(n);
  if (!b) abort();
  for (i = 0; i < n; i++) b[i] = (unsigned char)a[i] == (unsigned char)before ? (char)after : a[i];
  r = fic_ffi_string(b, n);
  free(b);
  return r;
}


/* ---- String and bytes ---- */

fic_ffi_vec t5_text_bytes(const char *a, size_t n) {
  uint8_t *d;
  fic_ffi_vec v = fic_ffi_vector_alloc(FIC_EL_U8, n, (void **)&d);
  if (n) memcpy(d, a, n);
  return v;
}

/* one byte per character, the low bits of its code (Data.ByteString.Char8.pack with mask 255, Builder.string7 with 127) */
fic_ffi_vec t5_text_low_bytes(const char *a, size_t n, int64_t mask) {
  uint8_t *d;
  size_t i, k = 0;
  uint32_t c;
  fic_ffi_vec v;
  for (i = 0; i < n; i++) k += ((unsigned char)a[i] & 0xC0u) != 0x80u;
  v = fic_ffi_vector_alloc(FIC_EL_U8, k, (void **)&d);
  if (k == n) { if (n) memcpy(d, a, n); return v; }
  /* the low 8 bits of a code are in its last two bytes */
  for (i = 0, k = 0; i < n; k++) {
    c = (unsigned char)a[i++];
    while (i < n && ((unsigned char)a[i] & 0xC0u) == 0x80u) c = (c << 6) | ((unsigned char)a[i++] & 0x3Fu);
    d[k] = (uint8_t)(c & (uint32_t)mask);
  }
  return v;
}

/* the bytes as UTF-8, repaired where they are not */
fic_str t5_bytes_text(const uint8_t *a, size_t n, int64_t from, int64_t to) {
  clamp(&from, &to, n);
  return fic_ffi_string((const char *)a + from, (size_t)(to - from));
}

/* every byte is the character with its code */
fic_str t5_bytes_latin1(const uint8_t *a, size_t n, int64_t from, int64_t to) {
  size_t k = 0;
  int64_t i;
  char *b;
  fic_str r;
  clamp(&from, &to, n);
  for (i = from; i < to; i++) k += a[i] >= 0x80u;
  if (k == 0) return fic_ffi_string((const char *)a + from, (size_t)(to - from));
  b = (char *)malloc((size_t)(to - from) + k);
  if (!b) abort();
  for (i = from, k = 0; i < to; i++) {
    if (a[i] < 0x80u) b[k++] = (char)a[i];
    else { b[k++] = (char)(0xC0u | (a[i] >> 6)); b[k++] = (char)(0x80u | (a[i] & 0x3Fu)); }
  }
  r = fic_ffi_string(b, k);
  free(b);
  return r;
}

/* Data.ByteString.UTF8.decode (utf8-string): the width of the character at p, and *ok = 0 where it gives U+FFFD. It differs from
   the usual repair: U+FFFE and U+FFFF are not accepted, and a bad sequence takes the bytes read so far, not one. */
static size_t decode(const uint8_t *p, size_t n, int *ok) {
  uint32_t c = p[0], d;
#define FOLLOWS(i) (n > (i) && (p[i] & 0xC0u) == 0x80u)
  *ok = 0;
  if (c < 0x80u) { *ok = 1; return 1; }
  if (c < 0xC0u || c >= 0xF8u || !FOLLOWS(1)) return 1;
  if (c < 0xE0u) { *ok = c >= 0xC2u; return *ok ? 2 : 1; }
  if (!FOLLOWS(2)) return 2;
  if (c < 0xF0u) {
    d = ((c & 0x0Fu) << 12) | ((uint32_t)(p[1] & 0x3Fu) << 6) | (p[2] & 0x3Fu);
    *ok = (d >= 0x800u && d < 0xD800u) || (d > 0xDFFFu && d < 0xFFFEu);
    return 3;
  }
  if (!FOLLOWS(3)) return 3;
  d = ((c & 0x07u) << 18) | ((uint32_t)(p[1] & 0x3Fu) << 12) | ((uint32_t)(p[2] & 0x3Fu) << 6) | (p[3] & 0x3Fu);
  *ok = d >= 0x10000u && d < 0x110000u;
  return 4;
#undef FOLLOWS
}

/* Data.ByteString.UTF8.toString */
fic_str t5_bytes_utf8(const uint8_t *a, size_t n, int64_t from, int64_t to) {
  const uint8_t *p, *end;
  size_t out = 0, bad = 0, w;
  int ok;
  char *b;
  fic_str r;
  clamp(&from, &to, n);
  end = a + to;
  for (p = a + from; p < end; p += w) { w = decode(p, (size_t)(end - p), &ok); out += ok ? w : 3; bad += !ok; }
  if (bad == 0) return fic_ffi_string((const char *)a + from, (size_t)(to - from));
  b = (char *)malloc(out);
  if (!b) abort();
  for (p = a + from, out = 0; p < end; p += w) {
    w = decode(p, (size_t)(end - p), &ok);
    if (ok) { memcpy(b + out, p, w); out += w; } else { memcpy(b + out, "\xEF\xBF\xBD", 3); out += 3; }
  }
  r = fic_ffi_string(b, out);
  free(b);
  return r;
}


/* ---- slices of byte vectors: the vector, the first index and the number of bytes ---- */

int64_t t5_bytes_compare(const uint8_t *a, size_t n, int64_t i, int64_t la, const uint8_t *b, size_t m, int64_t j, int64_t lb) {
  int64_t ie = i + la, je = j + lb;
  clamp(&i, &ie, n); clamp(&j, &je, m);
  return lexical(a + i, (size_t)(ie - i), b + j, (size_t)(je - j));
}

/* where the second slice is first found in the first one, counted from its start; -1 if it is not there */
int64_t t5_bytes_find(const uint8_t *a, size_t n, int64_t i, int64_t la, const uint8_t *b, size_t m, int64_t j, int64_t lb) {
  int64_t ie = i + la, je = j + lb;
  const uint8_t *p;
  clamp(&i, &ie, n); clamp(&j, &je, m);
  if (je == j) return 0;
  if (ie - i < je - j) return -1;
  p = (const uint8_t *)memmem(a + i, (size_t)(ie - i), b + j, (size_t)(je - j));
  return p ? (int64_t)(p - (a + i)) : -1;
}

int64_t t5_bytes_index(const uint8_t *a, size_t n, int64_t i, int64_t la, int64_t byte) {
  int64_t ie = i + la;
  const uint8_t *p;
  clamp(&i, &ie, n);
  if (ie == i) return -1;
  p = (const uint8_t *)memchr(a + i, (int)(byte & 255), (size_t)(ie - i));
  return p ? (int64_t)(p - (a + i)) : -1;
}

/* 1 if the bytes at the index are those of the text */
int64_t t5_text_at(const char *text, size_t n, const uint8_t *bytes, size_t size, int64_t at) {
    return at >= 0 && (size_t)at <= size && n <= size - (size_t)at && memcmp(text, bytes + at, n) == 0;
}

/* Kernel.Environment: "" if the variable is not there, else "=" and its value */
fic_str t5_environment(const char *name, size_t n) {
    char *key = (char *)malloc(n + 1), *text;
    const char *value;
    size_t k;
    fic_str r;
    if (!key) abort();
    memcpy(key, name, n); key[n] = 0;
    value = getenv(key);
    free(key);
    if (!value) return fic_ffi_string("", 0);
    k = strlen(value);
    text = (char *)malloc(k + 1);
    if (!text) abort();
    text[0] = '='; memcpy(text + 1, value, k);
    r = fic_ffi_string(text, k + 1);
    free(text);
    return r;
}
