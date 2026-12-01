/* WEB-misc: the kernel of elm/url (Url.percentEncode, Url.percentDecode), JavaScript's encodeURIComponent and decodeURIComponent
   (ECMAScript, Encode and Decode) on the UTF-8 bytes of a string. Emitted only by programs that call one of them (Ficus.Mono.WebMisc).
   * encode: the unreserved marks A-Z a-z 0-9 - _ . ! ~ * ' ( ) are kept, every other byte is %XX with upper case digits.
   * decode: NULL where JavaScript throws a URIError (Url.percentDecode gives Nothing): a '%' without two hex digits after it, a lead
     byte that is a continuation byte or longer than 4, a missing or wrong continuation, an overlong form, a surrogate, a code point
     above U+10FFFF. Every escape is decoded (decodeURIComponent has no reserved set); the other characters are copied. */

static int fic_url_hex(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

static fic_ref fic_url_encode(fic_ref s) {
  static const char hex[] = "0123456789ABCDEF";
  const unsigned char *p = (const unsigned char *)FIC_STR(s)->data;
  int64_t n = FIC_STR(s)->len, i, o = 0;
  char *buf = (char *)malloc((size_t)(3 * n + 1));
  fic_ref r;
  if (buf == NULL) abort();
  for (i = 0; i < n; i++) {
    unsigned char c = p[i];
    if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || (c != 0 && strchr("-_.!~*'()", c) != NULL))
      buf[o++] = (char)c;
    else { buf[o++] = '%'; buf[o++] = hex[c >> 4]; buf[o++] = hex[c & 15]; }
  }
  r = fic_str_new(buf, o);
  free(buf);
  return r;
}

/* the byte of the escape at p[i] (a '%' and two hex digits within n), or -1 */
static int fic_url_escape(const char *p, int64_t n, int64_t i) {
  int h, l;
  if (i + 2 >= n || p[i] != '%') return -1;
  h = fic_url_hex(p[i + 1]); l = fic_url_hex(p[i + 2]);
  return h < 0 || l < 0 ? -1 : h * 16 + l;
}

static fic_ref fic_url_decode(fic_ref s) {
  const char *p = FIC_STR(s)->data;
  int64_t n = FIC_STR(s)->len, i = 0, o = 0;
  char *buf = (char *)malloc((size_t)(n + 1));
  fic_ref r;
  if (buf == NULL) abort();
  while (i < n) {
    int b, k, len;
    uint32_t cp, min;
    if (p[i] != '%') { buf[o++] = p[i++]; continue; }
    if ((b = fic_url_escape(p, n, i)) < 0) goto fail;
    i += 3;
    if (b < 0x80) { buf[o++] = (char)b; continue; }
    if ((b & 0xE0) == 0xC0) { len = 2; cp = (uint32_t)(b & 0x1F); min = 0x80; }
    else if ((b & 0xF0) == 0xE0) { len = 3; cp = (uint32_t)(b & 0x0F); min = 0x800; }
    else if ((b & 0xF8) == 0xF0) { len = 4; cp = (uint32_t)(b & 0x07); min = 0x10000; }
    else goto fail;                                         /* a continuation byte, or a lead of more than 4 bytes */
    buf[o++] = (char)b;
    for (k = 1; k < len; k++) {
      int c = fic_url_escape(p, n, i);
      if (c < 0 || (c & 0xC0) != 0x80) goto fail;
      i += 3;
      cp = (cp << 6) | (uint32_t)(c & 0x3F);
      buf[o++] = (char)c;
    }
    if (cp < min || (cp >= 0xD800 && cp <= 0xDFFF) || cp > 0x10FFFF) goto fail;
  }
  r = fic_str_new(buf, o);
  free(buf);
  return r;
fail:
  free(buf);
  return NULL;
}
