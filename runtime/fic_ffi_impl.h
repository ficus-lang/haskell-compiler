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
  for (i = 0; i < n; ) { k = fic_ffi_utf8_at(p + i, n - i, &bad); if (k) { out += k; i += k; } else { out += 3; i += bad; nbad++; } }
  /* F1 (FFI-a1 review): copy unchanged only when nothing was repaired (a 3 byte bad prefix keeps out == n) */
  if (nbad == 0) return fic_str_new(p0, (int64_t)n);
  buf = (char *)malloc(out);
  if (!buf) { fputs("out of memory\n", stderr); exit(1); }
  for (i = 0, out = 0; i < n; ) {
    k = fic_ffi_utf8_at(p + i, n - i, &bad);
    if (k) { memcpy(buf + out, p + i, k); out += k; i += k; }
    else { buf[out++] = (char)0xEF; buf[out++] = (char)0xBF; buf[out++] = (char)0xBD; i += bad; }
  }
  r = fic_str_new(buf, (int64_t)out);
  free(buf);
  return r;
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
