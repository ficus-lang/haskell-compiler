/* the C FFI (FFI-a1): what a shim calls (runtime/fic_ffi.h declares it), and the repair of a Char result */
static uint32_t fic_ffi_char(uint32_t c) { return (c > 0x10FFFFu || (c >= 0xD800u && c <= 0xDFFFu)) ? 0xFFFDu : c; }

/* the length of the valid UTF-8 sequence at p (1 to 4), or 0 when it is not valid; *bad is then the length of its maximal
   valid prefix (at least 1), which becomes one U+FFFD (as JavaScript's TextDecoder) */
static size_t fic_ffi_utf8_at(const unsigned char *p, size_t n, size_t *bad) {
  unsigned char c = p[0], lo = 0x80, hi = 0xBF;
  size_t need, i;
  if (c < 0x80) return 1;
  if (c >= 0xC2 && c <= 0xDF) need = 2;
  else if (c >= 0xE0 && c <= 0xEF) { need = 3; if (c == 0xE0) lo = 0xA0; if (c == 0xED) hi = 0x9F; }
  else if (c >= 0xF0 && c <= 0xF4) { need = 4; if (c == 0xF0) lo = 0x90; if (c == 0xF4) hi = 0x8F; }
  else { *bad = 1; return 0; }
  for (i = 1; i < need; i++) {
    unsigned char lo_i = i == 1 ? lo : 0x80, hi_i = i == 1 ? hi : 0xBF;
    if (i >= n || p[i] < lo_i || p[i] > hi_i) { *bad = i; return 0; }
  }
  return need;
}

/* RT-PERF1: the length of the run of ASCII bytes at the start of p[0, n), 8 bytes at a time (memcpy loads: no alignment or aliasing
   assumption; the test of the high bits does not depend on the byte order) */
static size_t fic_ffi_ascii_run(const unsigned char *p, size_t n) {
  size_t i = 0;
  uint64_t w;
  while (n - i >= 8) {
    memcpy(&w, p + i, 8);
    if ((w & UINT64_C(0x8080808080808080)) != 0) break;
    i += 8;
  }
  while (i < n && p[i] < 0x80) i++;
  return i;
}

/* the offset of the first byte of p[0, n) that does not start a valid UTF-8 sequence, or -1 (the same offset as a byte by byte walk
   of fic_ffi_utf8_at: an ASCII run holds no bad sequence, and a sequence starts where the run ends) */
static inline int64_t fic_ffi_utf8_bad(const char *p0, size_t n) {
  const unsigned char *p = (const unsigned char *)p0;
  size_t i = 0, k, bad;
  while (i < n) {
    i += fic_ffi_ascii_run(p + i, n - i);
    if (i >= n) break;
    k = fic_ffi_utf8_at(p + i, n - i, &bad);
    if (k == 0) return (int64_t)i;
    i += k;
  }
  return -1;
}

fic_ref fic_ffi_string(const char *p0, size_t n) {
  const unsigned char *p = (const unsigned char *)p0;
  size_t i = 0, out = 0, k, bad = 0, nbad = 0;
  char *buf;
  fic_ref r;
  if (n == 0) return fic_str_new("", 0);
  /* F3 (FFI-a1 review): each byte becomes at most 3 (U+FFFD), and the length must fit int64_t */
#ifndef FIC_MT
  if (n > (SIZE_MAX - 1) / 3 || n > (size_t)INT64_MAX / 3) { fflush(stdout); fputs("fic_ffi_string: string too long\n", stderr); exit(1); }
#else
  if (n > (SIZE_MAX - 1) / 3 || n > (size_t)INT64_MAX / 3) { fic_mt_crash_flush(); fputs("fic_ffi_string: string too long\n", stderr); exit(1); }
#endif
  for (i = 0; i < n; ) {
    k = fic_ffi_ascii_run(p + i, n - i);
    if (k) { out += k; i += k; continue; }
    k = fic_ffi_utf8_at(p + i, n - i, &bad);
    if (k) { out += k; i += k; } else { out += 3; i += bad; nbad++; }
  }
  /* F1 (FFI-a1 review): copy unchanged only when nothing was repaired (a 3 byte bad prefix keeps out == n) */
  if (nbad == 0) return fic_str_new(p0, (int64_t)n);
  buf = (char *)malloc(out);
  if (!buf) { fputs("out of memory\n", stderr); exit(1); }
  for (i = 0, out = 0; i < n; ) {
    k = fic_ffi_ascii_run(p + i, n - i);
    if (k) { memcpy(buf + out, p + i, k); out += k; i += k; continue; }
    k = fic_ffi_utf8_at(p + i, n - i, &bad);
    if (k) { memcpy(buf + out, p + i, k); out += k; i += k; }
    else { buf[out++] = (char)0xEF; buf[out++] = (char)0xBF; buf[out++] = (char)0xBD; i += bad; }
  }
  r = fic_str_new(buf, (int64_t)out);
  free(buf);
  return r;
}

/* RT-PERF1: a string from bytes that the caller has just checked (fic_ffi_utf8_bad returned -1): the second walk of fic_ffi_string would
   find nothing to repair, so it is left out. Only for the very bytes that were checked. */
static inline fic_ref fic_ffi_string_valid(const char *p, size_t n) {
#ifndef FIC_MT
  if (n > (SIZE_MAX - 1) / 3 || n > (size_t)INT64_MAX / 3) { fflush(stdout); fputs("fic_ffi_string: string too long\n", stderr); exit(1); }
#else
  if (n > (SIZE_MAX - 1) / 3 || n > (size_t)INT64_MAX / 3) { fic_mt_crash_flush(); fputs("fic_ffi_string: string too long\n", stderr); exit(1); }
#endif
  return fic_str_new(p, (int64_t)n);
}

void fic_ffi_crash(const char *msg) {
#ifndef FIC_MT
  fflush(stdout);
#else
  fic_mt_crash_flush();                                            /* T1c-3 S4 */
#endif
  fputs(msg, stderr);
  fputc('\n', stderr);
  exit(1);
}
