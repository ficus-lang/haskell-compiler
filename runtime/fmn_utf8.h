/* fmn_utf8.h -- the kernels of the overlay module Utf8 (overlay/Utf8.fmn, docs/notes/UTF8.md). Needs fmn_string.h (the prelude) and
   fmn_vector.h; emitted only into programs that call one of them (Firmiana.Mono.Utf8). The names have no digit: the searches that
   pick the runtime files read a digest of the C in which every number is 0 (CGen.Pieces). A Vector Word8 holds its bytes flat, one byte
   each. All three functions BORROW their arguments (ownership `b` of the compiler's kernel table): the caller keeps its counts. */

/* the number of UTF-16 units of the text of the bytes of v, or -1 - the offset of the first byte that does not start a valid UTF-8
   sequence (the offset of fmn_ffi_utf8_bad, fmn_ffi_impl.h: Io.InvalidUtf8). One walk: ASCII runs 16 bytes at a time (memcpy loads,
   the test of the high bits does not depend on the byte order). A sequence of 2 or 3 bytes is one unit, of 4 bytes two. */
static FMN_UNUSED int64_t fmn_utf_scan(fmn_ref v) {
  const unsigned char *p = FMN_VECTOR(v)->data;
  size_t n = (size_t)FMN_VECTOR(v)->len, i = 0, less = 0;          /* units == n - less */
  while (i < n) {
    unsigned c = p[i];
    if (c < 0x80u) {
      i++;
      if (i < n && p[i] < 0x80u) {                                  /* a run: a lone space between two other characters pays no load */
        while (n - i >= 16u) {
          uint64_t a, b;
          memcpy(&a, p + i, 8); memcpy(&b, p + i + 8, 8);
          if (((a | b) & UINT64_C(0x8080808080808080)) != 0) break;
          i += 16u;
        }
        while (i < n && p[i] < 0x80u) i++;
      }
    } else if (c >= 0xC2u && c <= 0xDFu) {
      if (n - i < 2u || (p[i + 1] & 0xC0u) != 0x80u) goto bad;
      i += 2u; less += 1u;
    } else if (c >= 0xE0u && c <= 0xEFu) {
      if (n - i < 3u || (p[i + 1] & 0xC0u) != 0x80u || (p[i + 2] & 0xC0u) != 0x80u) goto bad;
      if ((c == 0xE0u && p[i + 1] < 0xA0u) || (c == 0xEDu && p[i + 1] >= 0xA0u)) goto bad;      /* overlong; a surrogate */
      i += 3u; less += 2u;
    } else if (c >= 0xF0u && c <= 0xF4u) {
      if (n - i < 4u || (p[i + 1] & 0xC0u) != 0x80u || (p[i + 2] & 0xC0u) != 0x80u || (p[i + 3] & 0xC0u) != 0x80u) goto bad;
      if ((c == 0xF0u && p[i + 1] < 0x90u) || (c == 0xF4u && p[i + 1] >= 0x90u)) goto bad;      /* overlong; above U+10FFFF */
      i += 4u; less += 2u;
    } else goto bad;
  }
  return (int64_t)(n - less);
bad:
  return -1 - (int64_t)i;
}

/* a String of the bytes of v, which fmn_utf_scan has found valid with `units` units: one allocation and one copy. The size is checked
   first: on wasm32 a length near SIZE_MAX would wrap (7 bytes more than the object needs, because fmn_alloc rounds up to 8). */
static FMN_UNUSED fmn_ref fmn_utf_string(int64_t units, fmn_ref v) {
  int64_t n = FMN_VECTOR(v)->len;
  fmn_string *s;
  (void)fmn_size(n, 1, sizeof(fmn_string) + 1u + 7u);
  s = fmn_str_alloc(n);
  s->units = units;
  if (n > 0) memcpy(s->bytes, FMN_VECTOR(v)->data, (size_t)n);
  return &s->h;
}

/* the UTF-8 bytes of s: one allocation and one copy. The text of a String is valid UTF-8 (every reader, the FFI and Char.fromCode give
   U+FFFD for what is not; a slice that cuts a character gives U+FFFD for its half; a surrogate literal is refused in a build to C), so
   half a character is already the three bytes of U+FFFD and there is nothing to look at. */
static FMN_UNUSED fmn_ref fmn_utf_encode(fmn_ref s) {
  int64_t n = FMN_STR(s)->len;
  fmn_ref r;
  (void)fmn_size(n, 1, sizeof(fmn_vector) + 7u);
  r = fmn_vector_new(n, 1u, NULL);
  if (n > 0) memcpy(FMN_VECTOR(r)->data, FMN_STR(s)->data, (size_t)n);
  FMN_VECTOR(r)->len = n;
  return r;
}
