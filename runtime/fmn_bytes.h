/* The kernel of elm/bytes (Bytes, Bytes.Encode, Bytes.Decode), decisions L23 and L29; STAGE4-PLAN section 8. Emitted only into
   programs that use a fmn_bytes_ function (after fmn_ustring.h).

   A `Bytes` value is an immutable raw vector (fmn_vec, FMN_TAG_VEC_RAW, element size 1). `Bytes.Encode.encode` walks the `Encoder`
   value (an ordinary Elm custom type, the layouts are below) and writes a new vector. The readers of `Bytes.Decode` take the bytes
   and an offset and give the new offset and the value; a read that fails (not enough bytes) gives the
   offset -1: the combinators of overlay/FmnOverlayBytes.elm test it, so a failed decode needs no exception and frees everything.

   Ownership: every Bytes, Encoder and String argument is BORROWED; results are owned (new objects). */

static fmn_ref fmn_bytes_new(int64_t n) {
  fmn_ref v = fmn_vec_new(n < 1 ? 1 : n, 1, FMN_TAG_VEC_RAW);
  FMN_VEC(v)->len = n;
  return v;
}

static int64_t fmn_bytes_width(fmn_ref b) { return FMN_VEC(b)->len; }

static uint8_t fmn_bytes_eq(fmn_ref a, fmn_ref b) {
  return FMN_VEC(a)->len == FMN_VEC(b)->len && memcmp(FMN_VEC(a)->data, FMN_VEC(b)->data, (size_t)FMN_VEC(a)->len) == 0;
}

/* Bytes.Encode.getStringWidth: the number of bytes of the UTF-8 text */
static int64_t fmn_bytes_string_width(fmn_ref s) { return FMN_STR(s)->len; }

/* ---- Bytes.Encode.encode ----
   type Encoder = I8 Int | I16 Endianness Int | I32 Endianness Int | U8 Int | U16 Endianness Int | U32 Endianness Int
                | F32 Endianness Float | F64 Endianness Float | Seq Int (List Encoder) | Utf8 Int String | Bytes Bytes
   (tags 0 to 10; Endianness is the enumeration LE = 0, BE = 1; the reference words of an object come first) */
typedef struct FMN_ALIAS fmn_bytes_en { fmn_hdr h; int64_t s0; } fmn_bytes_en;                 /* I8, U8 */
typedef struct FMN_ALIAS fmn_bytes_een { fmn_hdr h; uint8_t s0; int64_t s1; } fmn_bytes_een;   /* I16, I32, U16, U32 */
typedef struct FMN_ALIAS fmn_bytes_eef { fmn_hdr h; uint8_t s0; double s1; } fmn_bytes_eef;    /* F32, F64 */
typedef struct FMN_ALIAS fmn_bytes_ewr { fmn_hdr h; fmn_ref r0; int64_t s0; } fmn_bytes_ewr;   /* Seq, Utf8 */
typedef struct FMN_ALIAS fmn_bytes_er { fmn_hdr h; fmn_ref r0; } fmn_bytes_er;                 /* Bytes */
typedef struct FMN_ALIAS fmn_bytes_cell { fmn_hdr h; fmn_ref f0; fmn_ref f1; } fmn_bytes_cell; /* a cell of a List Encoder */

static int64_t fmn_bytes_enc_width(fmn_ref e) {
  switch (e->tag) {
  case 0u: case 3u: return 1;
  case 1u: case 4u: return 2;
  case 2u: case 5u: case 6u: return 4;
  case 7u: return 8;
  case 8u: {
    int64_t w = 0;
    fmn_ref p;
    for (p = ((fmn_bytes_ewr *)e)->r0; p->tag != 0u; p = ((fmn_bytes_cell *)p)->f1) w += fmn_bytes_enc_width(((fmn_bytes_cell *)p)->f0);
    return w; }
  case 9u: return FMN_STR(((fmn_bytes_ewr *)e)->r0)->len;
  default: return FMN_VEC(((fmn_bytes_er *)e)->r0)->len;
  }
}

static unsigned char *fmn_bytes_put(unsigned char *p, uint64_t v, int n, int le) {
  int i;
  for (i = 0; i < n; i++) p[le ? i : n - 1 - i] = (unsigned char)(v >> (8 * i));
  return p + n;
}

/* a double as the nearest single (round to nearest even; beyond the range: an infinity) */
static float fmn_bytes_to_f32(double x) {
  if (x != x) return (float)x;
  if (x >= 3.4028235677973366e38) return (float)HUGE_VAL;             /* FLT_MAX plus half a step and above */
  if (x <= -3.4028235677973366e38) return (float)-HUGE_VAL;
  if (x > 3.4028234663852886e38) return 3.4028234663852886e38f;
  if (x < -3.4028234663852886e38) return -3.4028234663852886e38f;
  return (float)x;
}

static unsigned char *fmn_bytes_enc_write(fmn_ref e, unsigned char *p) {
  switch (e->tag) {
  case 0u: case 3u: return fmn_bytes_put(p, (uint64_t)((fmn_bytes_en *)e)->s0, 1, 1);
  case 1u: case 4u: return fmn_bytes_put(p, (uint64_t)((fmn_bytes_een *)e)->s1, 2, ((fmn_bytes_een *)e)->s0 == 0);
  case 2u: case 5u: return fmn_bytes_put(p, (uint64_t)((fmn_bytes_een *)e)->s1, 4, ((fmn_bytes_een *)e)->s0 == 0);
  case 6u: {
    float f = fmn_bytes_to_f32(((fmn_bytes_eef *)e)->s1);
    uint32_t u;
    memcpy(&u, &f, 4);
    return fmn_bytes_put(p, u, 4, ((fmn_bytes_eef *)e)->s0 == 0); }
  case 7u: {
    uint64_t u;
    memcpy(&u, &((fmn_bytes_eef *)e)->s1, 8);
    return fmn_bytes_put(p, u, 8, ((fmn_bytes_eef *)e)->s0 == 0); }
  case 8u: {
    fmn_ref q;
    for (q = ((fmn_bytes_ewr *)e)->r0; q->tag != 0u; q = ((fmn_bytes_cell *)q)->f1) p = fmn_bytes_enc_write(((fmn_bytes_cell *)q)->f0, p);
    return p; }
  case 9u: {
    fmn_ref s = ((fmn_bytes_ewr *)e)->r0;
    if (FMN_STR(s)->len > 0) memcpy(p, FMN_STR(s)->data, (size_t)FMN_STR(s)->len);
    return p + FMN_STR(s)->len; }
  default: {
    fmn_ref b = ((fmn_bytes_er *)e)->r0;
    if (FMN_VEC(b)->len > 0) memcpy(p, FMN_VEC(b)->data, (size_t)FMN_VEC(b)->len);
    return p + FMN_VEC(b)->len; }
  }
}

static fmn_ref fmn_bytes_encode(fmn_ref e) {
  fmn_ref r = fmn_bytes_new(fmn_bytes_enc_width(e));
  fmn_bytes_enc_write(e, FMN_VEC(r)->data);
  return r;
}

/* ---- Bytes.Decode: the readers. Each returns the offset after the value, or -1 when the read fails ---- */

/* an integer of n bytes (1, 2 or 4) */
static int64_t fmn_bytes_read_int(int n, int is_signed, uint8_t le, fmn_ref bs, int64_t off, int64_t *out) {
  const unsigned char *d = FMN_VEC(bs)->data;
  uint64_t v = 0;
  int i;
  *out = 0;
  if (off < 0 || off > FMN_VEC(bs)->len - n) return -1;
  for (i = 0; i < n; i++) v |= (uint64_t)d[off + (le ? i : n - 1 - i)] << (8 * i);
  if (is_signed && ((v >> (8 * n - 1)) & 1u)) *out = (int64_t)v - ((int64_t)1 << (8 * n));
  else *out = (int64_t)v;
  return off + n;
}

static int64_t fmn_bytes_read_f32(uint8_t le, fmn_ref bs, int64_t off, double *out) {
  int64_t v;
  uint32_t u;
  float f;
  *out = 0;
  if (fmn_bytes_read_int(4, 0, le, bs, off, &v) < 0) return -1;
  u = (uint32_t)v;
  memcpy(&f, &u, 4);
  *out = (double)f;
  return off + 4;
}

static int64_t fmn_bytes_read_f64(uint8_t le, fmn_ref bs, int64_t off, double *out) {
  const unsigned char *d = FMN_VEC(bs)->data;
  uint64_t v = 0;
  int i;
  *out = 0;
  if (off < 0 || off > FMN_VEC(bs)->len - 8) return -1;
  for (i = 0; i < 8; i++) v |= (uint64_t)d[off + (le ? i : 7 - i)] << (8 * i);
  memcpy(out, &v, 8);
  return off + 8;
}

/* a copy of n bytes; *out is always a Bytes value (empty when the read fails) */
static int64_t fmn_bytes_read_bytes(int64_t n, fmn_ref bs, int64_t off, fmn_ref *out) {
  if (n < 0 || off < 0 || off > FMN_VEC(bs)->len - n) { *out = fmn_bytes_new(0); return -1; }
  *out = fmn_bytes_new(n);
  if (n > 0) memcpy(FMN_VEC(*out)->data, FMN_VEC(bs)->data + off, (size_t)n);
  return off + n;
}

/* the sequence at s[0] (n >= 1 bytes are left): its length when it is well formed UTF-8 (Unicode table 3-7); else *ok = 0 and the
   length of the maximal invalid subpart (the lead byte and the continuations that fit it, at least one byte), as WHATWG's decoder */
static int64_t fmn_bytes_utf8_seq(const unsigned char *s, int64_t n, int *ok) {
  unsigned char c = s[0], lo = 0x80u, hi = 0xBFu;
  int k, j;
  *ok = 1;
  if (c < 0x80u) return 1;
  if (c >= 0xC2u && c <= 0xDFu) k = 1;
  else if (c >= 0xE0u && c <= 0xEFu) { k = 2; if (c == 0xE0u) lo = 0xA0u; if (c == 0xEDu) hi = 0x9Fu; }
  else if (c >= 0xF0u && c <= 0xF4u) { k = 3; if (c == 0xF0u) lo = 0x90u; if (c == 0xF4u) hi = 0x8Fu; }
  else { *ok = 0; return 1; }
  for (j = 1; j <= k; j++) {
    if (j >= n || s[j] < lo || s[j] > hi) { *ok = 0; return j; }
    lo = 0x80u; hi = 0xBFu;
  }
  return k + 1;
}

/* does elm/bytes' _Bytes_read_string read past the end of the Bytes value? It takes each sequence's width from the lead byte alone
   (below 0x80: 1; 110xxxxx: 2; 1110xxxx: 3; anything else: 4), and getUint8 throws only past the end of the buffer, which has
   `left` bytes from s[0]; the string is the first n <= left of them */
static int fmn_bytes_elm_overrun(const unsigned char *s, int64_t n, int64_t left) {
  int64_t i, w;
  for (i = 0; i < n; i += w) {
    w = s[i] < 0x80u ? 1 : (s[i] & 0xE0u) == 0xC0u ? 2 : (s[i] & 0xF0u) == 0xE0u ? 3 : 4;
    if (w > left - i) return 1;
  }
  return 0;
}

/* a string of n bytes of UTF-8; *out is always a string (empty when the read fails). It fails when there are not n bytes, and on bytes
   that are not UTF-8 exactly when Elm fails (fmn_bytes_elm_overrun, rev 401). Otherwise each maximal invalid subpart within the n
   bytes becomes one U+FFFD, the rule of WHATWG and TextDecoder (rev 374), and the read ends after the n bytes; a byte order mark is kept */
static int64_t fmn_bytes_read_string(int64_t n, fmn_ref bs, int64_t off, fmn_ref *out) {
  const unsigned char *p;
  int64_t i, len, m = 0;
  int ok, bad = 0;
  if (n < 0 || off < 0 || off > FMN_VEC(bs)->len - n) { *out = fmn_str_new("", 0); return -1; }
  p = FMN_VEC(bs)->data + off;
  for (i = 0; i < n; i += len) { len = fmn_bytes_utf8_seq(p + i, n - i, &ok); m += ok ? len : 3; bad |= !ok; }
  if (!bad) *out = fmn_str_new((const char *)p, n);       /* well formed: every Elm width ends within the n bytes */
  else if (fmn_bytes_elm_overrun(p, n, FMN_VEC(bs)->len - off)) { *out = fmn_str_new("", 0); return -1; }
  else {
    fmn_string *s = fmn_str_alloc_sum(m);
    char *d = s->bytes;
    for (i = 0; i < n; i += len) {
      len = fmn_bytes_utf8_seq(p + i, n - i, &ok);
      if (ok) { memcpy(d, p + i, (size_t)len); d += len; }
      else { memcpy(d, "\xEF\xBF\xBD", 3); d += 3; }
    }
    s->units = fmn_str_units_of(s->data, m);
    *out = &s->h;
  }
  return off + n;
}
