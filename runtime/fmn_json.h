/* The kernel of elm/json (Json.Encode, Json.Decode), decisions L20, L21, L27, L28, L35, L36; STAGE4-PLAN section 8. Needs the closure runtime
   (fmn_word, fmn_apN), fmn_jsarray.h and fmn_ustring.h; emitted only into programs that use a fmn_json_ or fmn_jd_ function.

   A Json value (`Json.Encode.Value`) is an ordinary counted tree:
     null          the static object fmn_json_null_obj
     true, false   two static objects (tag FMN_TAG_JBOOL)
     a number      FMN_TAG_JINT {int64} (Encode.int, an integer literal that fits 64 bits) or FMN_TAG_JFLOAT {double} (L21)
     a string      the string object itself (FMN_TAG_STRING)
     an array      a JsArray of references (FMN_TAG_VEC_REF, fmn_jsarray.h)
     an object     FMN_TAG_JOBJ with two references: the keys (a JsArray of strings) and the values (a JsArray), in the order of a
                   JavaScript object (L35): first the keys that are canonical array indices ("0" to "4294967294") in numeric
                   order, then the others in insertion order; no duplicate keys (the last value wins, at the place of the first)
   A decoder (`Json.Decode.Decoder a`) is a tree of fmn_jdec nodes that fmn_jd_run interprets. Values of the type `a` are words
   (fmn_word, a struct boxed, as in a closure); a class code says what a word holds: 'p' a reference, 'i' Int, 'd' Float, 'c' Char,
   'e' an enumeration, Bool or unit. The primitive decoders are static objects.

   Ownership (the signatures are in Firmiana.Mono.Kernel): the functions that build a decoder CONSUME the decoders, closures and
   values they store; fmn_jd_run BORROWS the decoder and the value and gives an owned result or an owned `Error`; Json.Encode
   functions give owned values. Without -DFMN_RC nothing is counted or freed (FMN_RC_DUP, FMN_RC_DROP). */

#define FMN_TAG_JNULL  0xFFE0u
#define FMN_TAG_JBOOL  0xFFE1u
#define FMN_TAG_JINT   0xFFE2u
#define FMN_TAG_JFLOAT 0xFFE3u
#define FMN_TAG_JOBJ   0xFFE4u
#define FMN_TAG_JDEC   0xFFE5u

typedef struct fmn_jint { fmn_hdr h; int64_t i; } fmn_jint;
typedef struct fmn_jfloat { fmn_hdr h; double d; } fmn_jfloat;
typedef struct fmn_jbool { fmn_hdr h; uint8_t b; } fmn_jbool;
typedef struct fmn_jobj { fmn_hdr h; fmn_ref keys; fmn_ref vals; } fmn_jobj;

static fmn_hdr fmn_json_null_obj = { FMN_IMMORTAL, FMN_TAG_JNULL, 0, 0 };
static fmn_jbool fmn_json_false_obj = { { FMN_IMMORTAL, FMN_TAG_JBOOL, 0, 0 }, 0 };
static fmn_jbool fmn_json_true_obj = { { FMN_IMMORTAL, FMN_TAG_JBOOL, 0, 0 }, 1 };

static int64_t fmn_json_len(fmn_ref arr) { return FMN_VEC(arr)->len; }
static fmn_ref fmn_json_at(fmn_ref arr, int64_t i) { return fmn_ja_data(arr)[i].p; }

/* ---- Json.Encode ---- */

static fmn_ref fmn_json_null(void) { FMN_RC_DUP(&fmn_json_null_obj); return &fmn_json_null_obj; }
static fmn_ref fmn_json_bool(uint8_t b) { fmn_ref r = b ? &fmn_json_true_obj.h : &fmn_json_false_obj.h; FMN_RC_DUP(r); return r; }
static fmn_ref fmn_json_int(int64_t i) { fmn_jint *o = (fmn_jint *)fmn_alloc(sizeof(fmn_jint), FMN_TAG_JINT, 0); o->i = i; return &o->h; }
static fmn_ref fmn_json_float(double d) { fmn_jfloat *o = (fmn_jfloat *)fmn_alloc(sizeof(fmn_jfloat), FMN_TAG_JFLOAT, 0); o->d = d; return &o->h; }

/* an array from a List Value (the list is borrowed) */
static fmn_ref fmn_json_array_from(fmn_ref list) {
  int64_t n = 0, i = 0;
  fmn_ref p, r;
  for (p = list; p->tag != 0u; p = ((fmn_us_cell *)p)->f1) n++;
  r = fmn_ja_new(n, FMN_TAG_VEC_REF);
  for (p = list; p->tag != 0u; p = ((fmn_us_cell *)p)->f1) { fmn_ref x = ((fmn_us_cell *)p)->f0; FMN_RC_DUP(x); fmn_ja_data(r)[i++].p = x; }
  return r;
}

static fmn_ref fmn_json_obj_new(fmn_ref keys, fmn_ref vals) {      /* consumes both arrays */
  fmn_jobj *o = (fmn_jobj *)fmn_alloc(sizeof(fmn_jobj), FMN_TAG_JOBJ, 2);
  o->keys = keys; o->vals = vals;
  return &o->h;
}

typedef struct fmn_json_kv { fmn_ref key; int64_t ix; int64_t num; } fmn_json_kv;

/* L35, L36: the number of a key that is a canonical array index of JavaScript ("0", or digits without a leading zero, at most
   4294967294), -1 for every other key */
static int64_t fmn_json_index_key(fmn_ref key) {
  const char *s = FMN_STR(key)->data;
  int64_t n = FMN_STR(key)->len, i, v = 0;
  if (n < 1 || n > 10 || (s[0] == '0' && n > 1)) return -1;
  for (i = 0; i < n; i++) { if (s[i] < '0' || s[i] > '9') return -1; v = v * 10 + (s[i] - '0'); }
  return v <= 4294967294LL ? v : -1;
}

static int fmn_json_kv_numcmp(const void *a, const void *b) {
  const fmn_json_kv *x = (const fmn_json_kv *)a, *y = (const fmn_json_kv *)b;
  return x->num < y->num ? -1 : x->num > y->num ? 1 : 0;
}
static int fmn_json_kv_cmp(const void *a, const void *b) {
  const fmn_json_kv *x = (const fmn_json_kv *)a, *y = (const fmn_json_kv *)b;
  int c = fmn_str_cmp(x->key, y->key);
  return c != 0 ? c : (x->ix < y->ix ? -1 : x->ix > y->ix ? 1 : 0);
}

/* an object from n keys and n values (the references in ks and vs are owned by the caller and are moved into the object or dropped):
   a key that occurs again replaces the value and keeps the place of its first occurrence */
static fmn_ref fmn_json_obj_build(fmn_ref *ks, fmn_ref *vs, int64_t n) {
  fmn_ref keys, vals;
  int64_t i, m = 0, nix = 0;
  if (n > 1) {
    fmn_json_kv *t = (fmn_json_kv *)malloc((size_t)n * sizeof(fmn_json_kv));
    if (t == NULL) fmn_oom();
    for (i = 0; i < n; i++) { t[i].key = ks[i]; t[i].ix = i; }
    qsort(t, (size_t)n, sizeof(fmn_json_kv), fmn_json_kv_cmp);
    for (i = 0; i < n; ) {
      int64_t j = i + 1;
      while (j < n && fmn_str_eq(t[i].key, t[j].key)) j++;
      if (j > i + 1) {                        /* t[i] is the first occurrence, t[j - 1] the last */
        int64_t first = t[i].ix, last = t[j - 1].ix, k;
        fmn_ref v = vs[last];
        for (k = i; k < j; k++) {
          int64_t x = t[k].ix;
          if (x != last) FMN_RC_DROP(vs[x]);
          if (x != first) { FMN_RC_DROP(ks[x]); ks[x] = NULL; }
          vs[x] = NULL;
        }
        vs[first] = v;
      }
      i = j;
    }
    free(t);
  }
  for (i = 0; i < n; i++) if (ks[i] != NULL) m++;
  keys = fmn_ja_new(m, FMN_TAG_VEC_REF);
  vals = fmn_ja_new(m, FMN_TAG_VEC_REF);
  m = 0;
  /* L35, the order of JavaScript objects: first the keys that are array indices, in ascending numeric order ... */
  for (i = 0; i < n; i++) if (ks[i] != NULL && fmn_json_index_key(ks[i]) >= 0) nix++;
  if (nix > 0) {
    fmn_json_kv *t = (fmn_json_kv *)malloc((size_t)nix * sizeof(fmn_json_kv));
    if (t == NULL) fmn_oom();
    for (i = 0; i < n; i++) if (ks[i] != NULL) { int64_t x = fmn_json_index_key(ks[i]); if (x >= 0) { t[m].key = ks[i]; t[m].ix = i; t[m].num = x; m++; } }
    qsort(t, (size_t)nix, sizeof(fmn_json_kv), fmn_json_kv_numcmp);
    for (m = 0; m < nix; m++) { fmn_ja_data(keys)[m].p = ks[t[m].ix]; fmn_ja_data(vals)[m].p = vs[t[m].ix]; ks[t[m].ix] = NULL; }
    free(t);
  }
  /* ... then the other keys in the order of their first occurrence */
  for (i = 0; i < n; i++) if (ks[i] != NULL) { fmn_ja_data(keys)[m].p = ks[i]; fmn_ja_data(vals)[m].p = vs[i]; m++; }
  return fmn_json_obj_new(keys, vals);
}

/* an object from a List String and a List Value of the same length (both borrowed) */
static fmn_ref fmn_json_object_from(fmn_ref klist, fmn_ref vlist) {
  int64_t n = 0, i = 0;
  fmn_ref p, q, r, *ks, *vs;
  for (p = klist; p->tag != 0u; p = ((fmn_us_cell *)p)->f1) n++;
  ks = (fmn_ref *)malloc((size_t)(n + 1) * sizeof(fmn_ref));
  vs = (fmn_ref *)malloc((size_t)(n + 1) * sizeof(fmn_ref));
  if (ks == NULL || vs == NULL) fmn_oom();
  for (p = klist, q = vlist; p->tag != 0u && q->tag != 0u; p = ((fmn_us_cell *)p)->f1, q = ((fmn_us_cell *)q)->f1) {
    ks[i] = ((fmn_us_cell *)p)->f0; vs[i] = ((fmn_us_cell *)q)->f0;
    FMN_RC_DUP(ks[i]); FMN_RC_DUP(vs[i]);
    i++;
  }
  r = fmn_json_obj_build(ks, vs, i);
  free(ks); free(vs);
  return r;
}

/* JSON.stringify's string: the two character escapes, \u00XX for the other control characters */
static void fmn_json_put_string(fmn_sb *b, fmn_ref s) {
  const char *d = FMN_STR(s)->data;
  int64_t n = FMN_STR(s)->len, i, from = 0;
  fmn_sb_putn(b, "\"", 1);
  for (i = 0; i < n; i++) {
    unsigned char c = (unsigned char)d[i];
    const char *esc = NULL;
    char u[8];
    switch (c) {
    case '"': esc = "\\\""; break;
    case '\\': esc = "\\\\"; break;
    case '\b': esc = "\\b"; break;
    case '\f': esc = "\\f"; break;
    case '\n': esc = "\\n"; break;
    case '\r': esc = "\\r"; break;
    case '\t': esc = "\\t"; break;
    default: if (c < 0x20u) { snprintf(u, sizeof u, "\\u%04x", (unsigned)c); esc = u; } break;
    }
    if (esc != NULL) { fmn_sb_putn(b, d + from, i - from); fmn_sb_puts(b, esc); from = i + 1; }
  }
  fmn_sb_putn(b, d + from, n - from);
  fmn_sb_putn(b, "\"", 1);
}

/* L41: nesting limit of the parser, printer and equality (each recurses once per level): 1,000,000 levels when `main` runs on the big
   stack (fmn_rt.h), the old 2000 where it does not; beyond it the parser fails (not valid JSON) and the printer and equality stop
   the program with a message */
#ifndef FMN_JSON_MAX_DEPTH
#  if !defined(FMN_NO_BIG_STACK) && (defined(__unix__) || defined(__APPLE__))
#    define FMN_JSON_MAX_DEPTH 1000000
#  elif defined(__wasm__)
     /* W1: the engine's call stack binds (wasmtime 512 KiB by default): measured about 590 bytes per level for the parser and 850
        for a decoder with Decode.lazy, so 500 levels leave room for the caller (firmiana-tests/w1depth/probe.py) */
#    define FMN_JSON_MAX_DEPTH 500
#  else
#    define FMN_JSON_MAX_DEPTH 2000
#  endif
#endif

static void fmn_json_too_deep(const char *what) {
  fprintf(stderr, "%s: the Json value is nested more than %d levels.\n", what, (int)FMN_JSON_MAX_DEPTH);
  FMN_CRASHING();
  exit(1);
}

static void fmn_json_put_indent(fmn_sb *b, int64_t indent, int64_t depth) {
  int64_t i;
  fmn_sb_putn(b, "\n", 1);
  for (i = 0; i < indent * depth; i++) fmn_sb_putn(b, " ", 1);
}

static void fmn_json_put(fmn_sb *b, fmn_ref v, int64_t indent, int64_t depth) {
  int64_t i, n;
  if (depth > FMN_JSON_MAX_DEPTH) fmn_json_too_deep("Json.Encode.encode");
  switch (v->tag) {
  case FMN_TAG_JNULL: fmn_sb_puts(b, "null"); break;
  case FMN_TAG_JBOOL: fmn_sb_puts(b, ((fmn_jbool *)v)->b ? "true" : "false"); break;
  case FMN_TAG_JINT: fmn_sb_int(b, ((fmn_jint *)v)->i); break;
  case FMN_TAG_JFLOAT: {
    double d = ((fmn_jfloat *)v)->d;
    if (d != d || d > 1.7976931348623157e308 || d < -1.7976931348623157e308) fmn_sb_puts(b, "null");   /* L20 */
    else fmn_sb_float(b, d);
    break; }
  case FMN_TAG_STRING: fmn_json_put_string(b, v); break;
  case FMN_TAG_VEC_REF:
    n = fmn_json_len(v);
    if (n == 0) { fmn_sb_puts(b, "[]"); break; }
    fmn_sb_putn(b, "[", 1);
    for (i = 0; i < n; i++) {
      if (i > 0) fmn_sb_putn(b, ",", 1);
      if (indent > 0) fmn_json_put_indent(b, indent, depth + 1);
      fmn_json_put(b, fmn_json_at(v, i), indent, depth + 1);
    }
    if (indent > 0) fmn_json_put_indent(b, indent, depth);
    fmn_sb_putn(b, "]", 1);
    break;
  case FMN_TAG_JOBJ: {
    fmn_jobj *o = (fmn_jobj *)v;
    n = fmn_json_len(o->keys);
    if (n == 0) { fmn_sb_puts(b, "{}"); break; }
    fmn_sb_putn(b, "{", 1);
    for (i = 0; i < n; i++) {
      if (i > 0) fmn_sb_putn(b, ",", 1);
      if (indent > 0) fmn_json_put_indent(b, indent, depth + 1);
      fmn_json_put_string(b, fmn_json_at(o->keys, i));
      fmn_sb_puts(b, indent > 0 ? ": " : ":");
      fmn_json_put(b, fmn_json_at(o->vals, i), indent, depth + 1);
    }
    if (indent > 0) fmn_json_put_indent(b, indent, depth);
    fmn_sb_putn(b, "}", 1);
    break; }
  default: fmn_sb_puts(b, "null"); break;
  }
}

/* Json.Encode.encode: JSON.stringify(value, null, indent); the indentation is at most 10 spaces, as in JavaScript */
static fmn_ref fmn_json_encode(int64_t indent, fmn_ref v) {
  fmn_sb b;
  fmn_sb_init(&b);
  fmn_json_put(&b, v, indent < 0 ? 0 : indent > 10 ? 10 : indent, 0);
  return fmn_sb_str(&b);
}

/* ---- equality of values: structural; a number equals a number of the same value; objects whatever the order of their keys ---- */

static int64_t fmn_json_find_key(fmn_ref keys, fmn_ref name) {
  int64_t i, n = fmn_json_len(keys);
  for (i = 0; i < n; i++) if (fmn_str_eq(fmn_json_at(keys, i), name)) return i;
  return -1;
}

static uint8_t fmn_json_eq_d(fmn_ref a, fmn_ref b, int64_t depth) {
  int64_t i, n;
  if (a == b) return 1;
  if (depth > FMN_JSON_MAX_DEPTH) fmn_json_too_deep("Json equality");
  if ((a->tag == FMN_TAG_JINT || a->tag == FMN_TAG_JFLOAT) && (b->tag == FMN_TAG_JINT || b->tag == FMN_TAG_JFLOAT)) {
    if (a->tag == FMN_TAG_JINT && b->tag == FMN_TAG_JINT) return ((fmn_jint *)a)->i == ((fmn_jint *)b)->i;
    return fmn_f_eq(a->tag == FMN_TAG_JINT ? (double)((fmn_jint *)a)->i : ((fmn_jfloat *)a)->d,
                    b->tag == FMN_TAG_JINT ? (double)((fmn_jint *)b)->i : ((fmn_jfloat *)b)->d);
  }
  if (a->tag != b->tag) return 0;
  switch (a->tag) {
  case FMN_TAG_JNULL: return 1;
  case FMN_TAG_JBOOL: return ((fmn_jbool *)a)->b == ((fmn_jbool *)b)->b;
  case FMN_TAG_STRING: return fmn_str_eq(a, b);
  case FMN_TAG_VEC_REF:
    n = fmn_json_len(a);
    if (n != fmn_json_len(b)) return 0;
    for (i = 0; i < n; i++) if (!fmn_json_eq_d(fmn_json_at(a, i), fmn_json_at(b, i), depth + 1)) return 0;
    return 1;
  case FMN_TAG_JOBJ: {
    fmn_jobj *x = (fmn_jobj *)a, *y = (fmn_jobj *)b;
    n = fmn_json_len(x->keys);
    if (n != fmn_json_len(y->keys)) return 0;
    for (i = 0; i < n; i++) {
      int64_t j = fmn_str_eq(fmn_json_at(x->keys, i), fmn_json_at(y->keys, i)) ? i : fmn_json_find_key(y->keys, fmn_json_at(x->keys, i));
      if (j < 0 || !fmn_json_eq_d(fmn_json_at(x->vals, i), fmn_json_at(y->vals, j), depth + 1)) return 0;
    }
    return 1; }
  default: return 0;
  }
}
static uint8_t fmn_json_eq(fmn_ref a, fmn_ref b) { return fmn_json_eq_d(a, b, 0); }

/* ---- the parser of JSON text (JSON.parse): NULL when the text is not valid JSON ---- */

typedef struct fmn_json_in { const unsigned char *p, *end; int depth; } fmn_json_in;

static void fmn_json_ws(fmn_json_in *in) {
  while (in->p < in->end && (*in->p == ' ' || *in->p == '\t' || *in->p == '\n' || *in->p == '\r')) in->p++;
}

static int fmn_json_hex4(fmn_json_in *in, uint32_t *out) {
  uint32_t v = 0;
  int i;
  if (in->end - in->p < 4) return 0;
  for (i = 0; i < 4; i++) {
    unsigned char c = in->p[i];
    if (c >= '0' && c <= '9') v = v * 16u + (uint32_t)(c - '0');
    else if (c >= 'a' && c <= 'f') v = v * 16u + (uint32_t)(c - 'a' + 10);
    else if (c >= 'A' && c <= 'F') v = v * 16u + (uint32_t)(c - 'A' + 10);
    else return 0;
  }
  in->p += 4;
  *out = v;
  return 1;
}

/* a string literal (in->p is after the opening quote); a lone surrogate escape becomes U+FFFD (strings are valid UTF-8) */
static fmn_ref fmn_json_parse_string(fmn_json_in *in) {
  fmn_sb b;
  fmn_sb_init(&b);
  for (;;) {
    const unsigned char *s = in->p;
    while (in->p < in->end && *in->p != '"' && *in->p != '\\' && *in->p >= 0x20u) in->p++;
    fmn_sb_putn(&b, (const char *)s, (int64_t)(in->p - s));
    if (in->p >= in->end || *in->p < 0x20u) { free(b.p); return NULL; }
    if (*in->p == '"') { in->p++; return fmn_sb_str(&b); }
    in->p++;                                          /* the backslash */
    if (in->p >= in->end) { free(b.p); return NULL; }
    switch (*in->p++) {
    case '"': fmn_sb_putn(&b, "\"", 1); break;
    case '\\': fmn_sb_putn(&b, "\\", 1); break;
    case '/': fmn_sb_putn(&b, "/", 1); break;
    case 'b': fmn_sb_putn(&b, "\b", 1); break;
    case 'f': fmn_sb_putn(&b, "\f", 1); break;
    case 'n': fmn_sb_putn(&b, "\n", 1); break;
    case 'r': fmn_sb_putn(&b, "\r", 1); break;
    case 't': fmn_sb_putn(&b, "\t", 1); break;
    case 'u': {
      uint32_t c, lo;
      char u[4];
      if (!fmn_json_hex4(in, &c)) { free(b.p); return NULL; }
      if (c >= 0xD800u && c < 0xDC00u) {
        const unsigned char *save = in->p;
        if (in->end - in->p >= 6 && in->p[0] == '\\' && in->p[1] == 'u' && (in->p += 2, fmn_json_hex4(in, &lo)) && lo >= 0xDC00u && lo < 0xE000u)
          c = 0x10000u + ((c - 0xD800u) << 10) + (lo - 0xDC00u);
        else { in->p = save; c = 0xFFFDu; }
      } else if (c >= 0xDC00u && c < 0xE000u) c = 0xFFFDu;
      fmn_sb_putn(&b, u, fmn_us_put(u, c));
      break; }
    default: free(b.p); return NULL;
    }
  }
}

/* a number: an integer literal that fits 64 bits is an Int value, everything else the nearest double (L21); "-0" is the double */
static fmn_ref fmn_json_parse_number(fmn_json_in *in) {
  const unsigned char *s = in->p;
  int integral = 1, neg = 0;
  char small[64], *buf = small, *stop;
  size_t n;
  fmn_ref r;
  if (in->p < in->end && *in->p == '-') { in->p++; neg = 1; }
  if (in->p >= in->end) return NULL;
  if (*in->p == '0') in->p++;
  else if (*in->p >= '1' && *in->p <= '9') { while (in->p < in->end && *in->p >= '0' && *in->p <= '9') in->p++; }
  else return NULL;
  if (in->p < in->end && *in->p == '.') {
    integral = 0; in->p++;
    if (in->p >= in->end || *in->p < '0' || *in->p > '9') return NULL;
    while (in->p < in->end && *in->p >= '0' && *in->p <= '9') in->p++;
  }
  if (in->p < in->end && (*in->p == 'e' || *in->p == 'E')) {
    integral = 0; in->p++;
    if (in->p < in->end && (*in->p == '+' || *in->p == '-')) in->p++;
    if (in->p >= in->end || *in->p < '0' || *in->p > '9') return NULL;
    while (in->p < in->end && *in->p >= '0' && *in->p <= '9') in->p++;
  }
  n = (size_t)(in->p - s);
  if (integral && n <= 20) {                           /* at most 19 digits and a sign can fit */
    uint64_t v = 0, limit = neg ? (uint64_t)1 << 63 : ((uint64_t)1 << 63) - 1u;
    const unsigned char *q = s + neg;
    int fits = 1;
    for (; q < in->p; q++) {
      uint64_t dgt = (uint64_t)(*q - '0');
      if (v > (limit - dgt) / 10u) { fits = 0; break; }
      v = v * 10u + dgt;
    }
    if (fits && !(neg && v == 0)) return fmn_json_int(neg ? (int64_t)(0u - v) : (int64_t)v);
  }
  if (n + 1 > sizeof small) { buf = (char *)malloc(n + 1); if (buf == NULL) fmn_oom(); }
  memcpy(buf, s, n); buf[n] = 0;
  r = fmn_json_float(strtod(buf, &stop));
  if (buf != small) free(buf);
  return r;
}

static fmn_ref fmn_json_parse_value(fmn_json_in *in);

static void fmn_json_drop_all(fmn_ref *xs, int64_t n) {
  int64_t i;
  for (i = 0; i < n; i++) FMN_RC_DROP(xs[i]);
  (void)xs; (void)i;
}

static fmn_ref fmn_json_parse_compound(fmn_json_in *in, int object) {
  fmn_ref *ks = NULL, *vs = NULL, r = NULL;
  int64_t n = 0, cap = 0, i;
  unsigned char close = object ? '}' : ']';
  int ok = 0;
  if (++in->depth > FMN_JSON_MAX_DEPTH) { in->depth--; return NULL; }
  fmn_json_ws(in);
  if (in->p < in->end && *in->p == close) { in->p++; ok = 1; }
  else for (;;) {
    fmn_ref k = NULL, v;
    if (object) {
      fmn_json_ws(in);
      if (in->p >= in->end || *in->p != '"') break;
      in->p++;
      k = fmn_json_parse_string(in);
      if (k == NULL) break;
      fmn_json_ws(in);
      if (in->p >= in->end || *in->p != ':') { FMN_RC_DROP(k); break; }
      in->p++;
    }
    v = fmn_json_parse_value(in);
    if (v == NULL) { if (k != NULL) FMN_RC_DROP(k); break; }
    if (n == cap) {
      cap = cap == 0 ? 8 : cap * 2;
      vs = (fmn_ref *)realloc(vs, (size_t)cap * sizeof(fmn_ref));
      if (vs == NULL) fmn_oom();
      if (object) { ks = (fmn_ref *)realloc(ks, (size_t)cap * sizeof(fmn_ref)); if (ks == NULL) fmn_oom(); }
    }
    if (object) ks[n] = k;
    vs[n++] = v;
    fmn_json_ws(in);
    if (in->p < in->end && *in->p == ',') { in->p++; continue; }
    if (in->p < in->end && *in->p == close) { in->p++; ok = 1; }
    break;
  }
  in->depth--;
  if (!ok) {
    if (object) fmn_json_drop_all(ks, n);
    fmn_json_drop_all(vs, n);
  } else if (object) {
    r = fmn_json_obj_build(ks, vs, n);
  } else {
    r = fmn_ja_new(n, FMN_TAG_VEC_REF);
    for (i = 0; i < n; i++) fmn_ja_data(r)[i].p = vs[i];
  }
  free(ks); free(vs);
  return r;
}

static fmn_ref fmn_json_parse_value(fmn_json_in *in) {
  fmn_json_ws(in);
  if (in->p >= in->end) return NULL;
  switch (*in->p) {
  case '{': in->p++; return fmn_json_parse_compound(in, 1);
  case '[': in->p++; return fmn_json_parse_compound(in, 0);
  case '"': in->p++; return fmn_json_parse_string(in);
  case 't': if (in->end - in->p >= 4 && memcmp(in->p, "true", 4) == 0) { in->p += 4; return fmn_json_bool(1); } return NULL;
  case 'f': if (in->end - in->p >= 5 && memcmp(in->p, "false", 5) == 0) { in->p += 5; return fmn_json_bool(0); } return NULL;
  case 'n': if (in->end - in->p >= 4 && memcmp(in->p, "null", 4) == 0) { in->p += 4; return fmn_json_null(); } return NULL;
  default: return fmn_json_parse_number(in);
  }
}

static fmn_ref fmn_json_parse(fmn_ref text) {          /* text borrowed; an owned value or NULL */
  fmn_json_in in;
  fmn_ref v;
  in.p = (const unsigned char *)FMN_STR(text)->data;
  in.end = in.p + FMN_STR(text)->len;
  in.depth = 0;
  v = fmn_json_parse_value(&in);
  if (v == NULL) return NULL;
  fmn_json_ws(&in);
  if (in.p != in.end) { FMN_RC_DROP(v); return NULL; }
  return v;
}

/* ---- Json.Decode: the decoders ---- */

enum { FMN_JD_STRING, FMN_JD_BOOL, FMN_JD_INT, FMN_JD_FLOAT, FMN_JD_VALUE, FMN_JD_KEYS,       /* the static ones */
       FMN_JD_NULL, FMN_JD_SUCCEED, FMN_JD_FAIL, FMN_JD_LIST, FMN_JD_ARRAY, FMN_JD_VALUES, FMN_JD_FIELD, FMN_JD_INDEX, FMN_JD_ONEOF,
       FMN_JD_MAP1, FMN_JD_MAP2, FMN_JD_ANDTHEN };

/* a, b, c: the first h.nptr of them are references (sub-decoders, a closure, a name, a list of decoders, a constant that is a
   reference); w: a constant that is not a reference; n: the index; code: the class code of the constant or of the result of f */
typedef struct fmn_jdec { fmn_hdr h; fmn_ref a; fmn_ref b; fmn_ref c; fmn_word w; int64_t n; uint8_t kind; char code; } fmn_jdec;
#define FMN_JDEC(r) ((fmn_jdec *)(r))

static fmn_jdec fmn_jd_statics[6] = {
  { { FMN_IMMORTAL, FMN_TAG_JDEC, 0, 0 }, NULL, NULL, NULL, { 0 }, 0, FMN_JD_STRING, 'p' },
  { { FMN_IMMORTAL, FMN_TAG_JDEC, 0, 0 }, NULL, NULL, NULL, { 0 }, 0, FMN_JD_BOOL, 'e' },
  { { FMN_IMMORTAL, FMN_TAG_JDEC, 0, 0 }, NULL, NULL, NULL, { 0 }, 0, FMN_JD_INT, 'i' },
  { { FMN_IMMORTAL, FMN_TAG_JDEC, 0, 0 }, NULL, NULL, NULL, { 0 }, 0, FMN_JD_FLOAT, 'd' },
  { { FMN_IMMORTAL, FMN_TAG_JDEC, 0, 0 }, NULL, NULL, NULL, { 0 }, 0, FMN_JD_VALUE, 'p' },
  { { FMN_IMMORTAL, FMN_TAG_JDEC, 0, 0 }, NULL, NULL, NULL, { 0 }, 0, FMN_JD_KEYS, 'p' }
};

static fmn_ref fmn_jd_prim(int kind) { fmn_ref r = &fmn_jd_statics[kind].h; FMN_RC_DUP(r); return r; }

static fmn_jdec *fmn_jd_new(int kind, unsigned nptr, char code) {
  fmn_jdec *d = (fmn_jdec *)fmn_alloc(sizeof(fmn_jdec), FMN_TAG_JDEC, (uint16_t)nptr);
  d->a = d->b = d->c = NULL; d->w.i = 0; d->n = 0; d->kind = (uint8_t)kind; d->code = code;
  return d;
}

/* Decode.null x and Decode.succeed x: the constant is consumed. R2c-small 5: `eq` (or NULL) is the structural `==` of the generated
   code at the exact type of a constant that is a reference; it is kept in the field c (not a counted reference: nptr is 1) */
typedef uint8_t (*fmn_jd_eqfn)(fmn_ref, fmn_ref);

static fmn_ref fmn_jd_const(int kind, char code, fmn_word x, fmn_jd_eqfn eq) {
  fmn_jdec *d = fmn_jd_new(kind, code == 'p' ? 1u : 0u, code);
  if (code == 'p') { d->a = x.p; d->c = (fmn_ref)(uintptr_t)eq; } else d->w = x;
  return &d->h;
}
static fmn_ref fmn_jd_fail(fmn_ref msg) { fmn_jdec *d = fmn_jd_new(FMN_JD_FAIL, 1u, 'p'); d->a = msg; return &d->h; }
static fmn_ref fmn_jd_list(int kind, fmn_ref sub) { fmn_jdec *d = fmn_jd_new(kind, 1u, 'p'); d->a = sub; return &d->h; }   /* LIST, ARRAY, VALUES */
static fmn_ref fmn_jd_field(fmn_ref name, fmn_ref sub) { fmn_jdec *d = fmn_jd_new(FMN_JD_FIELD, 2u, 'p'); d->a = name; d->b = sub; return &d->h; }
static fmn_ref fmn_jd_index(int64_t i, fmn_ref sub) { fmn_jdec *d = fmn_jd_new(FMN_JD_INDEX, 1u, 'p'); d->a = sub; d->n = i; return &d->h; }
static fmn_ref fmn_jd_oneof(fmn_ref list) { fmn_jdec *d = fmn_jd_new(FMN_JD_ONEOF, 1u, 'p'); d->a = list; return &d->h; }
static fmn_ref fmn_jd_map1(char code, fmn_ref f, fmn_ref d1) { fmn_jdec *d = fmn_jd_new(FMN_JD_MAP1, 2u, code); d->a = f; d->b = d1; return &d->h; }
static fmn_ref fmn_jd_map2(char code, fmn_ref f, fmn_ref d1, fmn_ref d2) {
  fmn_jdec *d = fmn_jd_new(FMN_JD_MAP2, 3u, code); d->a = f; d->b = d1; d->c = d2; return &d->h;
}
static fmn_ref fmn_jd_andthen(fmn_ref f, fmn_ref d1) { fmn_jdec *d = fmn_jd_new(FMN_JD_ANDTHEN, 2u, 'p'); d->a = f; d->b = d1; return &d->h; }

/* ---- the Error values of Json.Decode: Field String Error | Index Int Error | OneOf (List Error) | Failure String Value ---- */

typedef struct FMN_ALIAS fmn_jd_e2 { fmn_hdr h; fmn_ref r0; fmn_ref r1; } fmn_jd_e2;
typedef struct FMN_ALIAS fmn_jd_ei { fmn_hdr h; fmn_ref r0; int64_t s0; } fmn_jd_ei;
typedef struct FMN_ALIAS fmn_jd_e1 { fmn_hdr h; fmn_ref r0; } fmn_jd_e1;

static fmn_ref fmn_jd_err_field(fmn_ref name, fmn_ref err) {       /* name borrowed, err consumed */
  fmn_jd_e2 *e = (fmn_jd_e2 *)fmn_alloc(sizeof(fmn_jd_e2), 0u, 2);
  FMN_RC_DUP(name);
  e->r0 = name; e->r1 = err;
  return &e->h;
}
static fmn_ref fmn_jd_err_index(int64_t i, fmn_ref err) {
  fmn_jd_ei *e = (fmn_jd_ei *)fmn_alloc(sizeof(fmn_jd_ei), 1u, 1);
  e->r0 = err; e->s0 = i;
  return &e->h;
}
static fmn_ref fmn_jd_err_oneof(fmn_ref list) {
  fmn_jd_e1 *e = (fmn_jd_e1 *)fmn_alloc(sizeof(fmn_jd_e1), 2u, 1);
  e->r0 = list;
  return &e->h;
}
static fmn_ref fmn_jd_failure(fmn_ref msg, fmn_ref val) {          /* msg consumed, val borrowed */
  fmn_jd_e2 *e = (fmn_jd_e2 *)fmn_alloc(sizeof(fmn_jd_e2), 3u, 2);
  FMN_RC_DUP(val);
  e->r0 = msg; e->r1 = val;
  return &e->h;
}
static fmn_ref fmn_jd_expecting(const char *what, fmn_ref val) {
  fmn_sb b;
  fmn_sb_init(&b);
  fmn_sb_puts(&b, "Expecting ");
  fmn_sb_puts(&b, what);
  return fmn_jd_failure(fmn_sb_str(&b), val);
}

/* a list cell of the element class `code` (the layouts of the generated code: the reference words first) */
typedef struct FMN_ALIAS fmn_jd_ci { fmn_hdr h; fmn_ref r0; int64_t s0; } fmn_jd_ci;
typedef struct FMN_ALIAS fmn_jd_cd { fmn_hdr h; fmn_ref r0; double s0; } fmn_jd_cd;
typedef struct FMN_ALIAS fmn_jd_cc { fmn_hdr h; fmn_ref r0; uint32_t s0; } fmn_jd_cc;
typedef struct FMN_ALIAS fmn_jd_ce { fmn_hdr h; fmn_ref r0; uint8_t s0; } fmn_jd_ce;

static fmn_ref fmn_jd_cons(char code, fmn_word x, fmn_ref tail) {
  switch (code) {
  case 'p': return fmn_us_cons_cell(x.p, tail);
  case 'i': { fmn_jd_ci *c = (fmn_jd_ci *)fmn_alloc(sizeof(fmn_jd_ci), 1u, 1); c->r0 = tail; c->s0 = x.i; return &c->h; }
  case 'd': { fmn_jd_cd *c = (fmn_jd_cd *)fmn_alloc(sizeof(fmn_jd_cd), 1u, 1); c->r0 = tail; c->s0 = x.d; return &c->h; }
  case 'c': { fmn_jd_cc *c = (fmn_jd_cc *)fmn_alloc(sizeof(fmn_jd_cc), 1u, 1); c->r0 = tail; c->s0 = x.c; return &c->h; }
  default: { fmn_jd_ce *c = (fmn_jd_ce *)fmn_alloc(sizeof(fmn_jd_ce), 1u, 1); c->r0 = tail; c->s0 = x.b; return &c->h; }
  }
}

/* ---- the interpreter. dec and val are borrowed. On success: NULL, *out the result (owned) and *code its class code.
        On failure: an owned Error. ---- */

static fmn_ref fmn_jd_run(fmn_ref dec, fmn_ref val, fmn_word *out, char *code);

/* the elements of an array (or the values of an object: keys != NULL) with one decoder, as a list */
static fmn_ref fmn_jd_run_seq(fmn_ref sub, fmn_ref arr, fmn_ref keys, fmn_word *out) {
  int64_t n = fmn_json_len(arr), i;
  fmn_word *xs = (fmn_word *)malloc((size_t)(n + 1) * sizeof(fmn_word));
  char ec = 'p';
  fmn_ref list;
  if (xs == NULL) fmn_oom();
  for (i = 0; i < n; i++) {
    fmn_ref err = fmn_jd_run(sub, fmn_json_at(arr, i), &xs[i], &ec);
    if (err != NULL) {
      int64_t k;
      if (ec == 'p') for (k = 0; k < i; k++) FMN_RC_DROP(xs[k].p);
      free(xs);
      return keys != NULL ? fmn_jd_err_field(fmn_json_at(keys, i), err) : fmn_jd_err_index(i, err);
    }
  }
  list = fmn_nil();
  for (i = n - 1; i >= 0; i--) list = fmn_jd_cons(ec, xs[i], list);
  free(xs);
  out->p = list;
  return NULL;
}

static fmn_ref fmn_jd_run(fmn_ref dec, fmn_ref val, fmn_word *out, char *code) {
  fmn_jdec *d = FMN_JDEC(dec);
  out->i = 0;
  *code = d->code;
  switch (d->kind) {
  case FMN_JD_STRING:
    if (val->tag != FMN_TAG_STRING) return fmn_jd_expecting("a STRING", val);
    FMN_RC_DUP(val); out->p = val;
    return NULL;
  case FMN_JD_BOOL:
    if (val->tag != FMN_TAG_JBOOL) return fmn_jd_expecting("a BOOL", val);
    out->b = ((fmn_jbool *)val)->b;
    return NULL;
  case FMN_JD_INT:
    if (val->tag == FMN_TAG_JINT) { out->i = ((fmn_jint *)val)->i; return NULL; }
    if (val->tag == FMN_TAG_JFLOAT) {                 /* L21: an integral number below 2^63 in size (1e3, 1.0, -0) */
      double x = ((fmn_jfloat *)val)->d;
      if (x >= -9223372036854775808.0 && x < 9223372036854775808.0 && x == (double)(int64_t)x) { out->i = (int64_t)x; return NULL; }
    }
    return fmn_jd_expecting("an INT", val);
  case FMN_JD_FLOAT:
    if (val->tag == FMN_TAG_JFLOAT) { out->d = ((fmn_jfloat *)val)->d; return NULL; }
    if (val->tag == FMN_TAG_JINT) { out->d = (double)((fmn_jint *)val)->i; return NULL; }
    return fmn_jd_expecting("a FLOAT", val);
  case FMN_JD_VALUE:
    FMN_RC_DUP(val); out->p = val;
    return NULL;
  case FMN_JD_KEYS: {
    fmn_ref keys, list;
    int64_t i;
    if (val->tag != FMN_TAG_JOBJ) return fmn_jd_expecting("an OBJECT", val);
    keys = ((fmn_jobj *)val)->keys;
    list = fmn_nil();
    for (i = fmn_json_len(keys) - 1; i >= 0; i--) { fmn_ref k = fmn_json_at(keys, i); FMN_RC_DUP(k); list = fmn_us_cons_cell(k, list); }
    out->p = list;
    return NULL; }
  case FMN_JD_NULL:
    if (val->tag != FMN_TAG_JNULL) return fmn_jd_expecting("null", val);
    if (d->code == 'p') { FMN_RC_DUP(d->a); out->p = d->a; } else *out = d->w;
    return NULL;
  case FMN_JD_SUCCEED:
    if (d->code == 'p') { FMN_RC_DUP(d->a); out->p = d->a; } else *out = d->w;
    return NULL;
  case FMN_JD_FAIL:
    FMN_RC_DUP(d->a);
    return fmn_jd_failure(d->a, val);
  case FMN_JD_LIST: case FMN_JD_ARRAY:            /* ARRAY: Decode.array (a list that the overlay turns into an Array) */
    if (val->tag != FMN_TAG_VEC_REF) return fmn_jd_expecting(d->kind == FMN_JD_LIST ? "a LIST" : "an ARRAY", val);
    return fmn_jd_run_seq(d->a, val, NULL, out);
  case FMN_JD_VALUES:
    if (val->tag != FMN_TAG_JOBJ) return fmn_jd_expecting("an OBJECT", val);
    return fmn_jd_run_seq(d->a, ((fmn_jobj *)val)->vals, ((fmn_jobj *)val)->keys, out);
  case FMN_JD_FIELD: {
    int64_t i = val->tag == FMN_TAG_JOBJ ? fmn_json_find_key(((fmn_jobj *)val)->keys, d->a) : -1;
    fmn_ref err;
    if (val->tag == FMN_TAG_VEC_REF) {                /* L36, as JavaScript: an array has the fields "length" and its indices */
      int64_t ix = fmn_json_index_key(d->a);
      if (ix >= 0 && ix < fmn_json_len(val)) {
        err = fmn_jd_run(d->b, fmn_json_at(val, ix), out, code);
        return err == NULL ? NULL : fmn_jd_err_field(d->a, err);
      }
      if (FMN_STR(d->a)->len == 6 && memcmp(FMN_STR(d->a)->data, "length", 6) == 0) {
        fmn_ref len = fmn_json_int(fmn_json_len(val));
        err = fmn_jd_run(d->b, len, out, code);
        FMN_RC_DROP(len);
        return err == NULL ? NULL : fmn_jd_err_field(d->a, err);
      }
    }
    if (i < 0) {
      fmn_sb b;
      fmn_sb_init(&b);
      fmn_sb_puts(&b, "Expecting an OBJECT with a field named `");
      fmn_sb_putn(&b, FMN_STR(d->a)->data, FMN_STR(d->a)->len);
      fmn_sb_puts(&b, "`");
      return fmn_jd_failure(fmn_sb_str(&b), val);
    }
    err = fmn_jd_run(d->b, fmn_json_at(((fmn_jobj *)val)->vals, i), out, code);
    return err == NULL ? NULL : fmn_jd_err_field(d->a, err); }
  case FMN_JD_INDEX: {
    fmn_ref err;
    if (val->tag != FMN_TAG_VEC_REF) return fmn_jd_expecting("an ARRAY", val);
    if (d->n < 0 || d->n >= fmn_json_len(val)) {      /* L28: a negative index fails like one that is too large */
      char what[120];
      snprintf(what, sizeof what, "a LONGER array. Need index %lld but only see %lld entries", (long long)d->n, (long long)fmn_json_len(val));
      return fmn_jd_expecting(what, val);
    }
    err = fmn_jd_run(d->a, fmn_json_at(val, d->n), out, code);
    return err == NULL ? NULL : fmn_jd_err_index(d->n, err); }
  case FMN_JD_ONEOF: {
    fmn_ref p, list, *errs = NULL;
    int64_t n = 0, cap = 0, i;
    for (p = d->a; p->tag != 0u; p = ((fmn_us_cell *)p)->f1) {
      fmn_ref err = fmn_jd_run(((fmn_us_cell *)p)->f0, val, out, code);
      if (err == NULL) { fmn_json_drop_all(errs, n); free(errs); return NULL; }
      if (n == cap) { cap = cap == 0 ? 4 : cap * 2; errs = (fmn_ref *)realloc(errs, (size_t)cap * sizeof(fmn_ref)); if (errs == NULL) fmn_oom(); }
      errs[n++] = err;
    }
    list = fmn_nil();
    for (i = n - 1; i >= 0; i--) list = fmn_us_cons_cell(errs[i], list);
    free(errs);
    return fmn_jd_err_oneof(list); }
  case FMN_JD_MAP1: {
    fmn_word x;
    char cx;
    fmn_ref err = fmn_jd_run(d->b, val, &x, &cx);
    if (err != NULL) return err;
    *out = fmn_ap1(d->a, cx == 'p' ? 1u : 0u, x);
    *code = d->code;
    return NULL; }
  case FMN_JD_MAP2: {
    fmn_word x, y;
    char cx, cy;
    fmn_ref err = fmn_jd_run(d->b, val, &x, &cx);
    if (err != NULL) return err;
    err = fmn_jd_run(d->c, val, &y, &cy);
    if (err != NULL) { if (cx == 'p') FMN_RC_DROP(x.p); return err; }
    *out = fmn_ap2(d->a, (cx == 'p' ? 1u : 0u) | (cy == 'p' ? 2u : 0u), x, y);
    *code = d->code;
    return NULL; }
  case FMN_JD_ANDTHEN: {
    fmn_word x;
    char cx;
    fmn_ref next, err = fmn_jd_run(d->b, val, &x, &cx);
    if (err != NULL) return err;
    next = fmn_ap1(d->a, cx == 'p' ? 1u : 0u, x).p;
    err = fmn_jd_run(next, val, out, code);
    FMN_RC_DROP(next);
    return err; }
  default:
    abort();
  }
}

/* Decode.decodeValue: NULL and *out on success, an owned Error otherwise */
static fmn_ref fmn_jd_decode_value(fmn_ref dec, fmn_ref val, fmn_word *out) {
  char code;
  return fmn_jd_run(dec, val, out, &code);
}

/* Decode.decodeString (L27: one fixed text for input that is not JSON; the value of the Failure is the input string) */
static fmn_ref fmn_jd_decode_string(fmn_ref dec, fmn_ref text, fmn_word *out) {
  fmn_ref v = fmn_json_parse(text), err;
  char code;
  if (v == NULL) return fmn_jd_failure(fmn_str_new("This is not valid JSON! Syntax error", 36), text);
  err = fmn_jd_run(dec, v, out, &code);
  FMN_RC_DROP(v);
  return err;
}

/* ---- equality of decoders: by structure, as Elm's `==` on the decoder objects. Functions are equal when they are the same closure
        and a runtime error otherwise (as Elm); a constant that is a reference is equal when it is the same object, the same string,
        the same Json value or (R2c-small 5) equal by the helper of its type: lists, tuples, records, Maybe, custom types ---- */

static uint8_t fmn_jd_eq(fmn_ref x, fmn_ref y);

static uint8_t fmn_jd_eq_const(fmn_jdec *a, fmn_jdec *b) {
  if (a->code != b->code) return 0;
  switch (a->code) {
  case 'p':
    if (a->a == b->a) return 1;
    if (a->a->tag != b->a->tag) return 0;
    if (a->a->tag == FMN_TAG_JDEC) return fmn_jd_eq(a->a, b->a);
    if (a->a->tag == FMN_TAG_STRING || (a->a->tag >= FMN_TAG_JNULL && a->a->tag <= FMN_TAG_JOBJ)) return fmn_json_eq(a->a, b->a);
    /* any other value: structurally, by the helper of its type (both decoders have the same type, so the same helper) */
    if (a->c != NULL) return ((fmn_jd_eqfn)(uintptr_t)a->c)(a->a, b->a);
    return 0;
  case 'i': return a->w.i == b->w.i;
  case 'd': return a->w.d == b->w.d;
  case 'c': return a->w.c == b->w.c;
  default: return a->w.b == b->w.b;
  }
}

static uint8_t fmn_jd_eq(fmn_ref x, fmn_ref y) {
  fmn_jdec *a = FMN_JDEC(x), *b = FMN_JDEC(y);
  if (x == y) return 1;
  if (a->kind != b->kind) return 0;
  switch (a->kind) {
  case FMN_JD_NULL: case FMN_JD_SUCCEED: return fmn_jd_eq_const(a, b);
  case FMN_JD_FAIL: return fmn_str_eq(a->a, b->a);
  case FMN_JD_LIST: case FMN_JD_ARRAY: case FMN_JD_VALUES: return fmn_jd_eq(a->a, b->a);
  case FMN_JD_FIELD: return fmn_str_eq(a->a, b->a) && fmn_jd_eq(a->b, b->b);
  case FMN_JD_INDEX: return a->n == b->n && fmn_jd_eq(a->a, b->a);
  case FMN_JD_ONEOF: {
    fmn_ref p = a->a, q = b->a;
    for (; p->tag != 0u && q->tag != 0u; p = ((fmn_us_cell *)p)->f1, q = ((fmn_us_cell *)q)->f1)
      if (!fmn_jd_eq(((fmn_us_cell *)p)->f0, ((fmn_us_cell *)q)->f0)) return 0;
    return p->tag == 0u && q->tag == 0u; }
  case FMN_JD_MAP1: case FMN_JD_ANDTHEN:
    if (a->a != b->a) fmn_panic_eq_fun();
    return fmn_jd_eq(a->b, b->b);
  case FMN_JD_MAP2:
    if (a->a != b->a) fmn_panic_eq_fun();
    return fmn_jd_eq(a->b, b->b) && fmn_jd_eq(a->c, b->c);
  default: return 1;
  }
}
