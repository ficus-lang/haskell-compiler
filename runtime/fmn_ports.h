/* fmn_ports.h -- effects slices E3a and E3b: the host interface of ports and flags (docs/E3-PORTS-DESIGN.md D1 to D4, D6 (Array),
 * D7, D8, D11, D12; the declarations and the rules for hosts are in runtime/fmn_ports_api.h, which comes just before this file).
 * Needs fmn_json.h; the port part (the second half) also needs fmn_sched.h. Emitted into programs that have ports or flags.
 *
 * Values. A host value is a node of a Json.Value (fmn_json.h). Three more kinds of object exist only here: an array or an object
 * being built (FMN_TAG_HV_ARR, FMN_TAG_HV_OBJ: a slot not set yet holds the static `unset` object), and a string being filled
 * (FMN_TAG_HV_STRBUF: a string object whose bytes are not checked yet). None of them can enter the program: fmn_port_send and the
 * setters take only sealed values. JUNDEF is JavaScript's undefined: the flags of a program started without flags (D11). Every
 * decoder refuses it, also Json.Value's (where Elm would let undefined into the program: a recorded deviation).
 *
 * Errors (D7). The generated decoders only say yes or no. On a no, and only then, fmn_pd_explain walks the value along a static
 * description of the type and builds the Error that Elm's decoder (Optimize.Port.toDecoder) gives: the same decoders in the same order
 * (oneOf [null, map Just] for Maybe; index 0, 1, 2 for a tuple; the fields of a record in the reverse of Elm's (length, bytes) order,
 * the order of foldM over Map.toList); fmn_jd_error_to_string is elm/json's errorToString. Success never pays for this. */

#define FMN_TAG_JUNDEF    0xFFE6u     /* JavaScript's undefined (absent flags; static) */
#define FMN_TAG_HV_ARR    0xFFE7u     /* an array being built: { items } (a JsArray of references) */
#define FMN_TAG_HV_OBJ    0xFFE8u     /* an object being built: { keys, vals } */
#define FMN_TAG_HV_UNSET  0xFFE9u     /* a slot of a builder that was not set (static) */
#define FMN_TAG_HV_STRBUF 0xFFEAu     /* a string being filled (fmn_hv_string_alloc) */

static fmn_hdr fmn_json_undef_obj = { FMN_IMMORTAL, FMN_TAG_JUNDEF, 0, 0 };
static fmn_hdr fmn_hv_unset_obj = { FMN_IMMORTAL, FMN_TAG_HV_UNSET, 0, 0 };
typedef struct { fmn_hdr h; fmn_ref items; } fmn_hv_arr_b;
typedef struct { fmn_hdr h; fmn_ref keys; fmn_ref vals; } fmn_hv_obj_b;

/* ---- the text of the last failure ---- */

static char *fmn_port_err_text;
static int fmn_app_started;                         /* fmn_app_start has run (it runs once) */

static int fmn_port_fail_n(int code, const char *s, size_t n) {
  char *t = (char *)malloc(n + 1);
  if (t == NULL) fmn_oom();
  if (n > 0) memcpy(t, s, n);
  t[n] = 0;
  free(fmn_port_err_text);
  fmn_port_err_text = t;
  return code;
}
static int fmn_port_fail(int code, const char *what, const char *name) {
  char buf[512];
  snprintf(buf, sizeof buf, what, name != NULL ? name : "");
  return fmn_port_fail_n(code, buf, strlen(buf));
}
const char *fmn_port_error(void) { return fmn_port_err_text != NULL ? fmn_port_err_text : ""; }

/* ---- UTF-8 (D4): the rule of a Firmiana String: no overlong forms, no surrogates, at most U+10FFFF ---- */

static int fmn_utf8_valid(const char *s, size_t n) {
  const unsigned char *p = (const unsigned char *)s, *e = p + n;
  while (p < e) {
    unsigned c = *p;
    if (c < 0x80u) { p++; continue; }
    if (c >= 0xC2u && c <= 0xDFu) {
      if (e - p < 2 || (p[1] & 0xC0u) != 0x80u) return 0;
      p += 2;
    } else if (c >= 0xE0u && c <= 0xEFu) {
      if (e - p < 3 || (p[1] & 0xC0u) != 0x80u || (p[2] & 0xC0u) != 0x80u) return 0;
      if (c == 0xE0u && p[1] < 0xA0u) return 0;                   /* overlong */
      if (c == 0xEDu && p[1] >= 0xA0u) return 0;                  /* a surrogate */
      p += 3;
    } else if (c >= 0xF0u && c <= 0xF4u) {
      if (e - p < 4 || (p[1] & 0xC0u) != 0x80u || (p[2] & 0xC0u) != 0x80u || (p[3] & 0xC0u) != 0x80u) return 0;
      if (c == 0xF0u && p[1] < 0x90u) return 0;                   /* overlong */
      if (c == 0xF4u && p[1] >= 0x90u) return 0;                  /* above U+10FFFF */
      p += 4;
    } else return 0;
  }
  return 1;
}

/* a node of a Json.Value (sealed): what a port, a setter and the readers accept */
static int fmn_hv_sealed(fmn_ref v) {
  if (v == NULL) return 0;
  switch (v->tag) {
  case FMN_TAG_JNULL: case FMN_TAG_JBOOL: case FMN_TAG_JINT: case FMN_TAG_JFLOAT: case FMN_TAG_STRING: case FMN_TAG_VEC_REF: case FMN_TAG_JOBJ:
  case FMN_TAG_JUINT: case FMN_TAG_HV_VEC:                 /* E3c, E3d (runtime/fmn_ports_fmn.h) */
    return 1;
  default:
    return 0;
  }
}

/* ---- build ---- */

/* the largest requests of the builders. WEB-size2: chosen by the width of size_t (wasm32 has 32 bits, where a shift by 40 or 48 is
   undefined); there every byte size below stays under SIZE_MAX / 2, as in fmn_pv_count_ok */
#define FMN_HV_MAX_BYTES ((size_t)(SIZE_MAX > 0xFFFFFFFFu ? (uint64_t)1 << 48 : (uint64_t)(SIZE_MAX / 2)))     /* of a string */
#define FMN_HV_MAX_ITEMS ((size_t)(SIZE_MAX > 0xFFFFFFFFu ? (uint64_t)1 << 40 : (uint64_t)(SIZE_MAX / 16)))    /* of an array or object */

fmn_hv fmn_hv_null(void) { return fmn_json_null(); }
fmn_hv fmn_hv_bool(int b) { return fmn_json_bool(b != 0 ? 1u : 0u); }
fmn_hv fmn_hv_int(int64_t i) { return fmn_json_int(i); }
fmn_hv fmn_hv_float(double d) { return fmn_json_float(d); }

fmn_hv fmn_hv_string(const char *utf8, size_t n) {
  if (utf8 == NULL && n > 0) return NULL;
  if (n > 0 && !fmn_utf8_valid(utf8, n)) return NULL;
  return fmn_str_new(n > 0 ? utf8 : "", (int64_t)n);
}

fmn_hv fmn_hv_string_alloc(size_t n, char **p) {
  fmn_string *s;
  if (p == NULL || n > FMN_HV_MAX_BYTES) return NULL;
  s = (fmn_string *)fmn_alloc(sizeof(fmn_string) + n + 1, FMN_TAG_HV_STRBUF, 0);
  s->len = (int64_t)n; s->units = 0; s->data = s->bytes; s->data[n] = 0;
  *p = s->data;
  return &s->h;
}

fmn_hv fmn_hv_string_seal(fmn_hv v) {
  fmn_string *s;
  if (v == NULL) return NULL;
  if (v->tag == FMN_TAG_STRING) return v;
  if (v->tag != FMN_TAG_HV_STRBUF) { FMN_RC_DROP(v); return NULL; }
  s = FMN_STR(v);
  s->data[s->len] = 0;
  if (!fmn_utf8_valid(s->data, (size_t)s->len)) { FMN_RC_DROP(v); return NULL; }
  s->units = fmn_str_units_of(s->data, s->len);
  v->tag = FMN_TAG_STRING;
  return v;
}

static fmn_ref fmn_hv_slots(size_t n) {                /* a JsArray of n unset slots */
  fmn_ref a = fmn_ja_new((int64_t)n, FMN_TAG_VEC_REF);
  size_t i;
  for (i = 0; i < n; i++) { FMN_RC_DUP(&fmn_hv_unset_obj); fmn_ja_data(a)[i].p = &fmn_hv_unset_obj; }
  return a;
}

fmn_hv fmn_hv_array(size_t n) {
  fmn_hv_arr_b *b;
  if (n > FMN_HV_MAX_ITEMS) return NULL;
  b = (fmn_hv_arr_b *)fmn_alloc(sizeof(fmn_hv_arr_b), FMN_TAG_HV_ARR, 1);
  b->items = fmn_hv_slots(n);
  return &b->h;
}

fmn_hv fmn_hv_object(size_t n) {
  fmn_hv_obj_b *b;
  if (n > FMN_HV_MAX_ITEMS) return NULL;
  b = (fmn_hv_obj_b *)fmn_alloc(sizeof(fmn_hv_obj_b), FMN_TAG_HV_OBJ, 2);
  b->keys = fmn_hv_slots(n); b->vals = fmn_hv_slots(n);
  return &b->h;
}

static void fmn_hv_put(fmn_ref arr, size_t i, fmn_ref v) {       /* consumes v */
  fmn_ref old = fmn_ja_data(arr)[i].p;
  fmn_ja_data(arr)[i].p = v;
  FMN_RC_DROP(old);
}

int fmn_hv_array_set(fmn_hv a, size_t i, fmn_hv v) {
  fmn_ref items;
  if (v == NULL) return fmn_port_fail(FMN_E_INVALID, "fmn_hv_array_set: no value%s", NULL);
  if (a == NULL || a->tag != FMN_TAG_HV_ARR) { FMN_RC_DROP(v); return fmn_port_fail(FMN_E_INVALID, "fmn_hv_array_set: not an array being built%s", NULL); }
  if (!fmn_hv_sealed(v)) { FMN_RC_DROP(v); return fmn_port_fail(FMN_E_INVALID, "fmn_hv_array_set: the value is an unsealed array, object or string%s", NULL); }
  items = ((fmn_hv_arr_b *)a)->items;
  if (i >= (size_t)fmn_ja_length(items)) { FMN_RC_DROP(v); return fmn_port_fail(FMN_E_INVALID, "fmn_hv_array_set: index out of range%s", NULL); }
  fmn_hv_put(items, i, v);
  return FMN_OK;
}

int fmn_hv_object_set(fmn_hv o, size_t i, const char *key, size_t kn, fmn_hv v) {
  fmn_hv_obj_b *b;
  if (v == NULL) return fmn_port_fail(FMN_E_INVALID, "fmn_hv_object_set: no value%s", NULL);
  if (o == NULL || o->tag != FMN_TAG_HV_OBJ) { FMN_RC_DROP(v); return fmn_port_fail(FMN_E_INVALID, "fmn_hv_object_set: not an object being built%s", NULL); }
  if (!fmn_hv_sealed(v)) { FMN_RC_DROP(v); return fmn_port_fail(FMN_E_INVALID, "fmn_hv_object_set: the value is an unsealed array, object or string%s", NULL); }
  b = (fmn_hv_obj_b *)o;
  if (i >= (size_t)fmn_ja_length(b->keys)) { FMN_RC_DROP(v); return fmn_port_fail(FMN_E_INVALID, "fmn_hv_object_set: index out of range%s", NULL); }
  if ((key == NULL && kn > 0) || (kn > 0 && !fmn_utf8_valid(key, kn))) { FMN_RC_DROP(v); return fmn_port_fail(FMN_E_INVALID, "fmn_hv_object_set: the key is not valid UTF-8%s", NULL); }
  fmn_hv_put(b->keys, i, fmn_str_new(kn > 0 ? key : "", (int64_t)kn));
  fmn_hv_put(b->vals, i, v);
  return FMN_OK;
}

static int fmn_hv_all_set(fmn_ref arr) {
  int64_t i, n = fmn_ja_length(arr);
  for (i = 0; i < n; i++) if (fmn_ja_data(arr)[i].p == &fmn_hv_unset_obj) return 0;
  return 1;
}

fmn_hv fmn_hv_finish(fmn_hv v) {
  if (v == NULL) return NULL;
  if (v->tag != FMN_TAG_HV_ARR && v->tag != FMN_TAG_HV_OBJ) return v;
#ifdef FMN_RC
  if (v->rc != 1) { fmn_port_fail(FMN_E_INVALID, "fmn_hv_finish: the builder is shared (retained)%s", NULL); FMN_RC_DROP(v); return NULL; }
#endif
  if (v->tag == FMN_TAG_HV_ARR) {
    fmn_ref items = ((fmn_hv_arr_b *)v)->items;
    if (!fmn_hv_all_set(items)) { fmn_port_fail(FMN_E_INVALID, "fmn_hv_finish: a slot of the array was not set%s", NULL); FMN_RC_DROP(v); return NULL; }
    FMN_RC_DUP(items);
    FMN_RC_DROP(v);
    return items;
  } else {
    fmn_hv_obj_b *b = (fmn_hv_obj_b *)v;
    int64_t i, n = fmn_ja_length(b->keys);
    fmn_ref *ks, *vs, r;
    if (!fmn_hv_all_set(b->keys)) { fmn_port_fail(FMN_E_INVALID, "fmn_hv_finish: a slot of the object was not set%s", NULL); FMN_RC_DROP(v); return NULL; }
    ks = (fmn_ref *)malloc((size_t)(n + 1) * sizeof(fmn_ref));
    vs = (fmn_ref *)malloc((size_t)(n + 1) * sizeof(fmn_ref));
    if (ks == NULL || vs == NULL) fmn_oom();
    for (i = 0; i < n; i++) {
      ks[i] = fmn_ja_data(b->keys)[i].p; vs[i] = fmn_ja_data(b->vals)[i].p;
      FMN_RC_DUP(ks[i]); FMN_RC_DUP(vs[i]);
    }
    FMN_RC_DROP(v);
    r = fmn_json_obj_build(ks, vs, n);                         /* L35 order; a later duplicate key wins */
    free(ks); free(vs);
    return r;
  }
}

/* ---- read ---- */

enum fmn_hv_kind fmn_hv_kind(fmn_hv v) {
  if (v == NULL) return FMN_HV_INVALID;
  switch (v->tag) {
  case FMN_TAG_JNULL: return FMN_HV_NULL;
  case FMN_TAG_JBOOL: return FMN_HV_BOOL;
  case FMN_TAG_JINT: return FMN_HV_INT;
  case FMN_TAG_JFLOAT: return FMN_HV_FLOAT;
  case FMN_TAG_STRING: return FMN_HV_STRING;
  case FMN_TAG_VEC_REF: return FMN_HV_ARRAY;
  case FMN_TAG_JOBJ: return FMN_HV_OBJECT;
  case FMN_TAG_JUINT: return FMN_HV_INT;
  case FMN_TAG_HV_VEC: return FMN_HV_VECTOR;
  default: return FMN_HV_INVALID;
  }
}

int fmn_hv_get_bool(fmn_hv v, int *out) {
  if (v == NULL || out == NULL || v->tag != FMN_TAG_JBOOL) return FMN_E_INVALID;
  *out = ((fmn_jbool *)v)->b;
  return FMN_OK;
}

/* an Int as Json.Decode.int takes it (L21): an Int node, or a Float node that is a whole number below 2^63 in size */
static int fmn_hv_int_of(fmn_ref v, int64_t *out) {
  if (v->tag == FMN_TAG_JINT) { *out = ((fmn_jint *)v)->i; return 1; }
  if (v->tag == FMN_TAG_JFLOAT) {
    double x = ((fmn_jfloat *)v)->d;
    if (x >= -9223372036854775808.0 && x < 9223372036854775808.0 && x == (double)(int64_t)x) { *out = (int64_t)x; return 1; }
  }
  return 0;
}

int fmn_hv_get_int(fmn_hv v, int64_t *out) {
  int64_t i;
  if (v == NULL || out == NULL || !fmn_hv_int_of(v, &i)) return FMN_E_INVALID;
  *out = i;
  return FMN_OK;
}

int fmn_hv_get_float(fmn_hv v, double *out) {
  if (v == NULL || out == NULL) return FMN_E_INVALID;
  if (v->tag == FMN_TAG_JFLOAT) { *out = ((fmn_jfloat *)v)->d; return FMN_OK; }
  if (v->tag == FMN_TAG_JINT) { *out = (double)((fmn_jint *)v)->i; return FMN_OK; }
  if (v->tag == FMN_TAG_JUINT) { *out = (double)((fmn_juint *)v)->u; return FMN_OK; }
  return FMN_E_INVALID;
}

const char *fmn_hv_get_string(fmn_hv v, size_t *n) {
  if (v == NULL || v->tag != FMN_TAG_STRING) return NULL;
  if (n != NULL) *n = (size_t)FMN_STR(v)->len;
  return FMN_STR(v)->data;
}

size_t fmn_hv_len(fmn_hv v) {
  if (v == NULL) return 0;
  if (v->tag == FMN_TAG_VEC_REF) return (size_t)fmn_json_len(v);
  if (v->tag == FMN_TAG_JOBJ) return (size_t)fmn_json_len(((fmn_jobj *)v)->keys);
  if (v->tag == FMN_TAG_HV_VEC) return (size_t)((fmn_hvvec *)v)->n;
  return 0;
}

fmn_hv fmn_hv_at(fmn_hv v, size_t i) {
  if (v == NULL || (v->tag != FMN_TAG_VEC_REF && v->tag != FMN_TAG_JOBJ) || i >= fmn_hv_len(v)) return NULL;   /* a raw vector: fmn_hv_vector */
  return v->tag == FMN_TAG_VEC_REF ? fmn_json_at(v, (int64_t)i) : fmn_json_at(((fmn_jobj *)v)->vals, (int64_t)i);
}

const char *fmn_hv_key(fmn_hv o, size_t i, size_t *n) {
  fmn_ref k;
  if (o == NULL || o->tag != FMN_TAG_JOBJ || i >= fmn_hv_len(o)) return NULL;
  k = fmn_json_at(((fmn_jobj *)o)->keys, (int64_t)i);
  if (n != NULL) *n = (size_t)FMN_STR(k)->len;
  return FMN_STR(k)->data;
}

fmn_hv fmn_hv_field(fmn_hv o, const char *key) {
  int64_t i, n;
  size_t kn;
  fmn_ref keys;
  if (o == NULL || key == NULL || o->tag != FMN_TAG_JOBJ) return NULL;
  keys = ((fmn_jobj *)o)->keys;
  n = fmn_json_len(keys); kn = strlen(key);
  for (i = 0; i < n; i++) {
    fmn_ref k = fmn_json_at(keys, i);
    if ((size_t)FMN_STR(k)->len == kn && memcmp(FMN_STR(k)->data, key, kn) == 0) return fmn_json_at(((fmn_jobj *)o)->vals, i);
  }
  return NULL;
}

fmn_hv fmn_hv_retain(fmn_hv v) { if (v != NULL) FMN_RC_DUP(v); return v; }
void fmn_hv_release(fmn_hv v) { if (v != NULL) FMN_RC_DROP(v); }

/* ---- JSON text (D8) ---- */

fmn_hv fmn_hv_from_json(const char *text, size_t n) {
  fmn_json_in in;
  fmn_ref v;
  if (text == NULL || !fmn_utf8_valid(text, n)) return NULL;
  in.p = (const unsigned char *)text; in.end = in.p + n; in.depth = 0;
  v = fmn_pv_parse_value(&in);                              /* E3c: JUINT, no depth limit (runtime/fmn_ports_fmn.h) */
  if (v == NULL) return NULL;
  fmn_json_ws(&in);
  if (in.p != in.end) { FMN_RC_DROP(v); return NULL; }
  return v;
}

char *fmn_hv_to_json(fmn_hv v, size_t *n) {
  fmn_sb b;
  if (!fmn_hv_sealed(v)) return NULL;
  fmn_sb_init(&b);
  fmn_pv_put(&b, v, 0, INT64_MAX);                         /* JSON.stringify (L20: NaN and the infinities are null); any depth (F2) */
  if (n != NULL) *n = (size_t)b.n;
  fmn_sb_putn(&b, "", 1);
  return b.p;
}

/* ---- elm/json's errorToString (Json.Decode 1.1.3), line for line ---- */

static void fmn_ets_indent(fmn_sb *out, const char *s, int64_t n) {       /* indent = String.join "\n    " (String.split "\n" str) */
  int64_t i, from = 0;
  for (i = 0; i < n; i++) if (s[i] == '\n') { fmn_sb_putn(out, s + from, i + 1 - from); fmn_sb_puts(out, "    "); from = i + 1; }
  fmn_sb_putn(out, s + from, n - from);
}

static void fmn_ets_encode4(fmn_sb *out, fmn_ref json) {                 /* indent (Json.Encode.encode 4 json) */
  if (json->tag == FMN_TAG_JUNDEF) fmn_sb_puts(out, "undefined");          /* JSON.stringify(undefined) + '' */
  else {
    fmn_sb b;
    fmn_sb_init(&b);
    fmn_pv_put(&b, json, 4, FMN_PORTS_ERR_BUDGET);         /* F2: any depth; a text past the budget ends with `...` */
    fmn_ets_indent(out, b.p, b.n);
    free(b.p);
  }
}

static void fmn_ets_help(fmn_sb *out, fmn_ref err, fmn_sb *ctx);

static void fmn_ets(fmn_sb *out, fmn_ref err) {                          /* errorToString error = errorToStringHelp error [] */
  fmn_sb ctx;
  fmn_sb_init(&ctx);
  fmn_ets_help(out, err, &ctx);
  free(ctx.p);
}

/* Char.isAlpha and Char.isAlphaNum are ASCII only */
static int fmn_ets_simple(fmn_ref f) {
  const unsigned char *s = (const unsigned char *)FMN_STR(f)->data;
  int64_t i, n = FMN_STR(f)->len;
  if (n == 0) return 0;
  if (!((s[0] >= 'a' && s[0] <= 'z') || (s[0] >= 'A' && s[0] <= 'Z'))) return 0;
  for (i = 1; i < n; i++) if (!((s[i] >= 'a' && s[i] <= 'z') || (s[i] >= 'A' && s[i] <= 'Z') || (s[i] >= '0' && s[i] <= '9'))) return 0;
  return 1;
}

/* ctx: String.join "" (List.reverse context), the path so far (it is empty exactly when the context is) */
static void fmn_ets_help(fmn_sb *out, fmn_ref err, fmn_sb *ctx) {
  for (;;) {
    switch (err->tag) {
    case 0u: {                                                            /* Field f err */
      fmn_ref f = ((fmn_jd_e2 *)err)->r0;
      if (fmn_ets_simple(f)) { fmn_sb_puts(ctx, "."); fmn_sb_putn(ctx, FMN_STR(f)->data, FMN_STR(f)->len); }
      else { fmn_sb_puts(ctx, "['"); fmn_sb_putn(ctx, FMN_STR(f)->data, FMN_STR(f)->len); fmn_sb_puts(ctx, "']"); }
      err = ((fmn_jd_e2 *)err)->r1;
      continue; }
    case 1u: {                                                            /* Index i err */
      char buf[32];
      snprintf(buf, sizeof buf, "[%lld]", (long long)((fmn_jd_ei *)err)->s0);
      fmn_sb_puts(ctx, buf);
      err = ((fmn_jd_ei *)err)->r0;
      continue; }
    case 2u: {                                                            /* OneOf errors */
      fmn_ref l = ((fmn_jd_e1 *)err)->r0, p;
      int64_t n = 0, i = 0;
      char buf[80];
      for (p = l; p->tag != 0u; p = ((fmn_us_cell *)p)->f1) n++;
      if (n == 0) {
        fmn_sb_puts(out, "Ran into a Json.Decode.oneOf with no possibilities");
        if (ctx->n == 0) fmn_sb_puts(out, "!"); else { fmn_sb_puts(out, " at json"); fmn_sb_putn(out, ctx->p, ctx->n); }
        return;
      }
      if (n == 1) { err = ((fmn_us_cell *)l)->f0; continue; }
      if (ctx->n == 0) fmn_sb_puts(out, "Json.Decode.oneOf");
      else { fmn_sb_puts(out, "The Json.Decode.oneOf at json"); fmn_sb_putn(out, ctx->p, ctx->n); }
      snprintf(buf, sizeof buf, " failed in the following %lld ways:", (long long)n);
      fmn_sb_puts(out, buf);
      for (p = l; p->tag != 0u; p = ((fmn_us_cell *)p)->f1) {           /* String.join "\n\n" (intro :: indexedMap errorOneOf errors) */
        fmn_sb one;
        snprintf(buf, sizeof buf, "\n\n\n\n(%lld) ", (long long)++i);   /* the join's "\n\n", then errorOneOf's "\n\n(i) " */
        fmn_sb_puts(out, buf);
        fmn_sb_init(&one);
        fmn_ets(&one, ((fmn_us_cell *)p)->f0);
        fmn_ets_indent(out, one.p, one.n);
        free(one.p);
      }
      return; }
    default: {                                                            /* Failure msg json */
      fmn_ref msg = ((fmn_jd_e2 *)err)->r0, json = ((fmn_jd_e2 *)err)->r1;
      if (ctx->n == 0) fmn_sb_puts(out, "Problem with the given value:\n\n");
      else { fmn_sb_puts(out, "Problem with the value at json"); fmn_sb_putn(out, ctx->p, ctx->n); fmn_sb_puts(out, ":\n\n    "); }
      fmn_ets_encode4(out, json);
      fmn_sb_puts(out, "\n\n");
      fmn_sb_putn(out, FMN_STR(msg)->data, FMN_STR(msg)->len);
      return; }
    }
  }
}

/* ---- the slow path of a decode failure: Elm's Error for a value that the type's decoder refuses (D7) ----
 *
 * A type is described by a string (generated by the compiler, Firmiana.Mono.CGen portDesc): i Int, f Float, b Bool, s String,
 * v Json.Value, u (), m<T> Maybe, l<T> List, a<T> Array, t<n><T1>..<Tn> a tuple, r<n>:<name>=<T>..<name>=<T> a record with its fields
 * in the order Elm's decoder tries them; E3c, E3d (Firmiana.Mono.PortFmn): c h n C H N W the sized integers, g Float32, V<T> Vector. */

static const char *fmn_pd_skip(const char *d) {
  switch (*d++) {
  case 'm': case 'l': case 'a': case 'V': return fmn_pd_skip(d);
  case 't': { int n = *d++ - '0'; while (n-- > 0) d = fmn_pd_skip(d); return d; }
  case 'r': {
    long n = strtol(d, (char **)&d, 10);
    d++;                                                       /* ':' */
    while (n-- > 0) { d = strchr(d, '=') + 1; d = fmn_pd_skip(d); }
    return d; }
  default: return d;
  }
}

static fmn_ref fmn_pd_failure(const char *text, fmn_ref v) { return fmn_jd_failure(fmn_str_new(text, (int64_t)strlen(text)), v); }

/* NULL when Elm's decoder (with the ranges of Firmiana's Int, L21) takes v; else that decoder's Error (owned). v borrowed. */
static fmn_ref fmn_pd_explain(const char *d, fmn_ref v) {
  switch (*d) {
  case 'i': { int64_t x; return fmn_hv_int_of(v, &x) ? NULL : fmn_jd_expecting("an INT", v); }
  case 'f': return v->tag == FMN_TAG_JINT || v->tag == FMN_TAG_JFLOAT || v->tag == FMN_TAG_JUINT ? NULL : fmn_jd_expecting("a FLOAT", v);
  case 'c': case 'h': case 'n': case 'C': case 'H': case 'N': case 'W': case 'g': return fmn_pv_explain_sized(*d, v);
  case 'V': {                                     /* E3c, E3d: a JSON array of the elements, or a raw vector of the element kind */
    int64_t i, n;
    int k = fmn_pv_desc_el(d[1]);
    char what[96];
    if (k >= 0) snprintf(what, sizeof what, "a raw vector of %s elements or an ARRAY", fmn_el_name[k]);
    else snprintf(what, sizeof what, "an ARRAY");
    if (v->tag == FMN_TAG_HV_VEC && k >= 0 && (int)((fmn_hvvec *)v)->elem == k) return NULL;
    if (v->tag != FMN_TAG_VEC_REF) return fmn_jd_expecting(what, v);
    n = fmn_json_len(v);
    for (i = 0; i < n; i++) { fmn_ref e = fmn_pd_explain(d + 1, fmn_json_at(v, i)); if (e != NULL) return fmn_jd_err_index(i, e); }
    return NULL; }
  case 'b': return v->tag == FMN_TAG_JBOOL ? NULL : fmn_jd_expecting("a BOOL", v);
  case 's': return v->tag == FMN_TAG_STRING ? NULL : fmn_jd_expecting("a STRING", v);
  case 'u': return v->tag == FMN_TAG_JNULL ? NULL : fmn_jd_expecting("null", v);
  case 'v':                                       /* Firmiana: undefined never enters a Json.Value (D11, a recorded deviation) */
    return v->tag != FMN_TAG_JUNDEF ? NULL
         : fmn_pd_failure("Expecting a value: no flags were given, and Firmiana does not pass JavaScript's undefined into a Json.Value", v);
  case 'm': {                                     /* oneOf [ null Nothing, map Just d ] */
    fmn_ref e;
    if (v->tag == FMN_TAG_JNULL) return NULL;
    e = fmn_pd_explain(d + 1, v);
    if (e == NULL) return NULL;
    return fmn_jd_err_oneof(fmn_us_cons_cell(fmn_jd_expecting("null", v), fmn_us_cons_cell(e, fmn_nil())));
  }
  case 'l': case 'a': {
    int64_t i, n;
    if (v->tag != FMN_TAG_VEC_REF) return fmn_jd_expecting(*d == 'l' ? "a LIST" : "an ARRAY", v);
    n = fmn_json_len(v);
    for (i = 0; i < n; i++) { fmn_ref e = fmn_pd_explain(d + 1, fmn_json_at(v, i)); if (e != NULL) return fmn_jd_err_index(i, e); }
    return NULL; }
  case 't': {                                     /* index 0 andThen index 1 (andThen index 2) */
    int i, n = d[1] - '0';
    const char *s = d + 2;
    for (i = 0; i < n; i++) {
      fmn_ref e;
      if (v->tag != FMN_TAG_VEC_REF) return fmn_jd_expecting("an ARRAY", v);
      if (i >= fmn_json_len(v)) {
        char what[120];
        snprintf(what, sizeof what, "a LONGER array. Need index %d but only see %lld entries", i, (long long)fmn_json_len(v));
        return fmn_jd_expecting(what, v);
      }
      e = fmn_pd_explain(s, fmn_json_at(v, i));
      if (e != NULL) return fmn_jd_err_index(i, e);
      s = fmn_pd_skip(s);
    }
    return NULL; }
  case 'r': {                                     /* field f1 d1 andThen field f2 d2 ...: the order of the description */
    const char *s;
    long k, n = strtol(d + 1, (char **)&s, 10);
    s++;                                          /* ':' */
    for (k = 0; k < n; k++) {
      const char *eq = strchr(s, '=');
      fmn_ref name = fmn_str_new(s, (int64_t)(eq - s)), e;
      int64_t at = v->tag == FMN_TAG_JOBJ ? fmn_json_find_key(((fmn_jobj *)v)->keys, name) : -1;
      if (at < 0) {
        fmn_sb b;
        fmn_sb_init(&b);
        fmn_sb_puts(&b, "Expecting an OBJECT with a field named `");
        fmn_sb_putn(&b, s, (int64_t)(eq - s));
        fmn_sb_puts(&b, "`");
        FMN_RC_DROP(name);
        return fmn_jd_failure(fmn_sb_str(&b), v);
      }
      e = fmn_pd_explain(eq + 1, fmn_json_at(((fmn_jobj *)v)->vals, at));
      if (e != NULL) { fmn_ref r = fmn_jd_err_field(name, e); FMN_RC_DROP(name); return r; }
      FMN_RC_DROP(name);
      s = fmn_pd_skip(eq + 1);
    }
    return NULL; }
  default:
    return NULL;
  }
}

/* the text of a refused value: errorToString of Elm's Error (prefix: the crash 2 line for flags, or nothing) */
static int fmn_pd_refuse(const char *prefix, const char *desc, fmn_ref v) {
  fmn_ref e = fmn_pd_explain(desc, v);
  fmn_sb b;
  fmn_sb_init(&b);
  fmn_sb_puts(&b, prefix);
  if (e != NULL) { fmn_ets(&b, e); FMN_RC_DROP(e); }
  else fmn_sb_puts(&b, "internal: the generated decoder refused a value that Elm's decoder takes");
  fmn_port_fail_n(FMN_E_DECODE, b.p, (size_t)b.n);
  free(b.p);
  return FMN_E_DECODE;
}

/* ---- Array payloads (D6): Elm's Array.fromList and a walk of the tree (elm/core 1.0.5 Array.elm: branchFactor 32, shiftStep 5;
        Node = SubTree (tag 0) | Leaf (tag 1)) ---- */

typedef struct FMN_ALIAS { fmn_hdr h; fmn_ref r0; } fmn_port_node;

static fmn_ref fmn_port_node_new(uint16_t tag, fmn_ref arr) {
  fmn_port_node *n = (fmn_port_node *)fmn_alloc(sizeof(fmn_port_node), tag, 1);
  n->r0 = arr;
  return &n->h;
}

/* Array.fromList of the n words xs (consumed: moved into the leaves); etag the tag of a leaf's JsArray */
static FMN_UNUSED void fmn_port_array_build(fmn_word *xs, int64_t n, uint16_t etag, int64_t *len, int64_t *shift, fmn_ref *tree, fmn_ref *tail) {
  int64_t leaves = n / 32, rest = n % 32, cnt, i, j;
  fmn_ref *nodes;
  *tail = fmn_ja_new(rest, etag);
  for (i = 0; i < rest; i++) fmn_ja_data(*tail)[i] = xs[leaves * 32 + i];
  if (leaves == 0) { *len = rest; *shift = 5; *tree = fmn_ja_new(0, FMN_TAG_VEC_REF); return; }
  nodes = (fmn_ref *)malloc((size_t)leaves * sizeof(fmn_ref));
  if (nodes == NULL) fmn_oom();
  for (i = 0; i < leaves; i++) {
    fmn_ref a = fmn_ja_new(32, etag);
    for (j = 0; j < 32; j++) fmn_ja_data(a)[j] = xs[i * 32 + j];
    nodes[i] = fmn_port_node_new(1u, a);
  }
  {                                                            /* builderToArray: depth = floor (logBase 32 (treeLen - 1)) */
    int64_t depth = (int64_t)floor(log((double)(leaves * 32 - 1)) / log(32.0));
    *len = rest + leaves * 32;
    *shift = depth * 5 > 5 ? depth * 5 : 5;
  }
  for (cnt = leaves;;) {                                       /* treeFromBuilder, compressNodes */
    int64_t groups = (cnt + 31) / 32;
    if (groups == 1) {
      *tree = fmn_ja_new(cnt, FMN_TAG_VEC_REF);
      for (i = 0; i < cnt; i++) fmn_ja_data(*tree)[i].p = nodes[i];
      break;
    }
    for (i = 0; i < groups; i++) {
      int64_t m = cnt - i * 32 < 32 ? cnt - i * 32 : 32;
      fmn_ref a = fmn_ja_new(m, FMN_TAG_VEC_REF);
      for (j = 0; j < m; j++) fmn_ja_data(a)[j].p = nodes[i * 32 + j];
      nodes[i] = fmn_port_node_new(0u, a);
    }
    cnt = groups;
  }
  free(nodes);
}

static void fmn_port_array_walk(fmn_ref tree, fmn_word *out, int64_t *k) {
  int64_t i, n = fmn_ja_length(tree);
  for (i = 0; i < n; i++) {
    fmn_ref node = fmn_ja_data(tree)[i].p, arr = ((fmn_port_node *)node)->r0;
    if (node->tag == 1u) { int64_t j, m = fmn_ja_length(arr); for (j = 0; j < m; j++) out[(*k)++] = fmn_ja_data(arr)[j]; }
    else fmn_port_array_walk(arr, out, k);
  }
}

/* the elements of an Array in order, borrowed (a malloc'd buffer of len words) */
static FMN_UNUSED fmn_word *fmn_port_array_words(fmn_ref tree, fmn_ref tail, int64_t len) {
  fmn_word *out = (fmn_word *)malloc((size_t)(len + 1) * sizeof(fmn_word));
  int64_t k = 0, i, m = fmn_ja_length(tail);
  if (out == NULL) fmn_oom();
  fmn_port_array_walk(tree, out, &k);
  for (i = 0; i < m; i++) out[k++] = fmn_ja_data(tail)[i];
  return out;
}

/* ---- flags (D11): the standalone program reads them from FMN_FLAGS (JSON text) or FMN_FLAGS_FILE (a file of JSON text); with
        neither the flags are absent (NULL: undefined). Both set, an unreadable file or text that is not JSON: a message, exit 1. ---- */

static FMN_UNUSED fmn_hv fmn_flags_env(void) {
  const char *t = getenv("FMN_FLAGS"), *f = getenv("FMN_FLAGS_FILE");
  int ht = t != NULL && *t != 0, hf = f != NULL && *f != 0;
  fmn_hv v;
  if (ht && hf) {
    fflush(stdout);
    fprintf(stderr, "FMN_FLAGS and FMN_FLAGS_FILE are both set: give the flags in one of them\n");
    exit(1);
  }
  if (ht) {
    v = fmn_hv_from_json(t, strlen(t));
    if (v == NULL) { fflush(stdout); fprintf(stderr, "FMN_FLAGS: not valid JSON: %s\n", t); exit(1); }
    return v;
  }
  if (hf) {
    FILE *fp = fopen(f, "rb");
    char *buf = NULL;
    size_t n = 0, cap = 0, k;
    if (fp == NULL) { fflush(stdout); fprintf(stderr, "FMN_FLAGS_FILE: cannot open %s\n", f); exit(1); }
    do {
      if (n == cap) { cap = cap == 0 ? 4096 : cap * 2; buf = cap == 0 ? NULL : (char *)realloc(buf, cap); if (buf == NULL) fmn_oom(); }
      k = fread(buf + n, 1, cap - n, fp);
      n += k;
    } while (k > 0);
    fclose(fp);
    v = fmn_hv_from_json(buf, n);
    free(buf);
    if (v == NULL) { fflush(stdout); fprintf(stderr, "FMN_FLAGS_FILE: %s is not valid JSON\n", f); exit(1); }
    return v;
  }
  return NULL;
}

/* the flags given to fmn_app_start (consumed; NULL is undefined): decoded by the generated decoder of the flags type, or Elm's crash 2
   text and FMN_E_DECODE */
typedef int (*fmn_flags_decode)(fmn_ref json, fmn_word *out);
static FMN_UNUSED int fmn_flags_take(fmn_hv flags, fmn_flags_decode dec, const char *desc, fmn_word *out) {
  fmn_ref v = flags != NULL ? flags : &fmn_json_undef_obj;
  if (flags != NULL && !fmn_hv_sealed(flags)) { FMN_RC_DROP(flags); return fmn_port_fail(FMN_E_INVALID, "fmn_app_start: the flags are an unsealed array, object or string%s", NULL); }
  if (!dec(v, out)) {
    int rc = fmn_pd_refuse("Problem with the flags given to your Elm program on initialization.\n\n", desc, v);
    if (flags != NULL) FMN_RC_DROP(flags);
    return rc;
  }
  if (flags != NULL) FMN_RC_DROP(flags);                    /* the decoded leaves keep the only counts (D3) */
  return FMN_OK;
}

/* ======== ports (only with the scheduler: a program that has ports) ======== */
#ifdef FMN_SCHED_H

/* the subscribers of an outgoing port (Elm's `subs` array): subscribe pushes onto the array (a delivery in progress sees the new
   callback), unsubscribe replaces it by a copy without the callback (a delivery in progress keeps the old one); refs = the table's
   count plus one per delivery that reads it */
typedef struct { fmn_port_fn fn; void *env; } fmn_port_sub;
typedef struct { size_t refs, n, cap; fmn_port_sub *items; } fmn_port_subs;
static fmn_port_subs *fmn_port_out_subs[FMN_MAX_MGR];
static const char *fmn_port_descs[FMN_MAX_MGR];
typedef int (*fmn_port_decode)(fmn_ref json, fmn_word *out);
static fmn_port_decode fmn_port_decoders[FMN_MAX_MGR];
static int fmn_ports_stopped;

static void fmn_port_subs_unref(fmn_port_subs *s) {
  if (s != NULL && --s->refs == 0) { free(s->items); free(s); }
}

static int fmn_port_find(const char *name, int kind) {
  int i;
  if (name == NULL) return -1;
  for (i = 0; i < fmn_nmgr; i++) if (fmn_mgrs[i].kind == kind && strcmp(fmn_mgrs[i].name, name) == 0) return i;
  return -1;
}

/* outgoing: onEffects router cmds state = for each value, every subscriber of this moment; then init (sleep 0) again */
static fmn_word fmn_port_out_effects(fmn_ref self, fmn_word router, fmn_word cmds, fmn_word state) {
  uint32_t gi = ((fmn_router *)router.p)->mgr;
  fmn_ref l;
  (void)self; (void)state;
  for (l = cmds.p; l->tag == 1u; l = ((fmn_sched_cell *)l)->tail) {
    fmn_ref v = ((fmn_sched_cell *)l)->head;
    fmn_port_subs *cur = fmn_port_out_subs[gi];             /* "grab a separate reference to subs in case unsubscribe is called" */
    size_t k;
    if (cur == NULL) continue;
    cur->refs++;
    for (k = 0; k < cur->n; k++) { fmn_port_sub s = cur->items[k]; s.fn(s.env, v); }
    fmn_port_subs_unref(cur);
  }
  FMN_RC_DROP(router.p); FMN_RC_DROP(cmds.p);
  FMN_RC_DUP(fmn_mgrs[gi].init);
  return fmn_w_p(fmn_mgrs[gi].init);
}
static const fmn_code fmn_port_out_code = { (void (*)(void))fmn_port_out_effects, 3u FMN_CODE_OWN0 };
static fmn_clo fmn_port_out_clo = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, &fmn_port_out_code };

static FMN_UNUSED void fmn_port_out_def(const char *name) {
  fmn_mgr *m = fmn_port_def(name, FMN_MGR_PORT_OUT);
  m->init = fmn_task_sleep(0); m->on_effects = &fmn_port_out_clo.h; m->has_cmd = 1; m->has_sub = 0; m->state_ref = 0;
}

/* incoming: onEffects router subs state = keep the subscriptions */
static fmn_word fmn_port_in_effects(fmn_ref self, fmn_word router, fmn_word subs, fmn_word state) {
  fmn_mgr *g = &fmn_mgrs[((fmn_router *)router.p)->mgr];
  fmn_ref old = g->port_subs;
  (void)self; (void)state;
  g->port_subs = subs.p;
  FMN_RC_DROP(old); FMN_RC_DROP(router.p);
  return fmn_w_p(fmn_task_succeed(FMN_W_UNIT, 0));
}
static const fmn_code fmn_port_in_code = { (void (*)(void))fmn_port_in_effects, 3u FMN_CODE_OWN0 };
static fmn_clo fmn_port_in_clo = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, &fmn_port_in_code };

/* desc: the description of the payload type (the slow path of a refused value) */
static FMN_UNUSED void fmn_port_in_def(const char *name, fmn_port_decode dec, int payload_ref, const char *desc) {
  fmn_mgr *m = fmn_port_def(name, FMN_MGR_PORT_IN);
  m->init = fmn_task_succeed(FMN_W_UNIT, 0); m->on_effects = &fmn_port_in_clo.h; m->has_cmd = 0; m->has_sub = 1; m->state_ref = 0;
  m->port_ref = payload_ref;
  fmn_port_decoders[fmn_nmgr - 1] = dec;
  fmn_port_descs[fmn_nmgr - 1] = desc;
}

int fmn_port_subscribe(const char *port, fmn_port_fn fn, void *env) {
  int i;
  fmn_port_subs *s;
  if (fmn_ports_stopped) return fmn_port_fail(FMN_E_STOPPED, "fmn_port_subscribe: the program has ended%s", NULL);
  if (fn == NULL) return fmn_port_fail(FMN_E_INVALID, "fmn_port_subscribe: no function%s", NULL);
  i = fmn_port_find(port, FMN_MGR_PORT_OUT);
  if (i < 0) return fmn_port_fail(FMN_E_NO_PORT, "there is no outgoing port `%s`", port);
  s = fmn_port_out_subs[i];
  if (s == NULL) {
    s = (fmn_port_subs *)calloc(1, sizeof(fmn_port_subs));
    if (s == NULL) fmn_oom();
    s->refs = 1;
    fmn_port_out_subs[i] = s;
  }
  if (s->n == s->cap) {
    size_t cap = s->cap == 0 ? 4 : s->cap * 2;
    fmn_port_sub *it = (fmn_port_sub *)realloc(s->items, cap * sizeof(fmn_port_sub));
    if (it == NULL) fmn_oom();
    s->items = it; s->cap = cap;
  }
  s->items[s->n].fn = fn; s->items[s->n].env = env; s->n++;
  return FMN_OK;
}

int fmn_port_unsubscribe(const char *port, fmn_port_fn fn, void *env) {
  int i;
  size_t k, j = 0;
  fmn_port_subs *s, *c;
  if (fmn_ports_stopped) return fmn_port_fail(FMN_E_STOPPED, "fmn_port_unsubscribe: the program has ended%s", NULL);
  i = fmn_port_find(port, FMN_MGR_PORT_OUT);
  if (i < 0) return fmn_port_fail(FMN_E_NO_PORT, "there is no outgoing port `%s`", port);
  s = fmn_port_out_subs[i];
  if (s == NULL) return FMN_OK;
  c = (fmn_port_subs *)calloc(1, sizeof(fmn_port_subs));    /* "copy subs into a new array in case unsubscribe is called within a callback" */
  if (c == NULL) fmn_oom();
  c->refs = 1; c->cap = s->n == 0 ? 1 : s->n;
  c->items = (fmn_port_sub *)malloc(c->cap * sizeof(fmn_port_sub));
  if (c->items == NULL) fmn_oom();
  for (k = 0; k < s->n; k++) {
    if (j == k && s->items[k].fn == fn && s->items[k].env == env) continue;   /* the first equal one only (indexOf, splice) */
    c->items[j++] = s->items[k];
  }
  c->n = j;
  fmn_port_out_subs[i] = c;
  fmn_port_subs_unref(s);
  return FMN_OK;
}

/* app.ports.<name>.send(value): v consumed. The value is decoded, the host's tree released (so the decoded leaves keep the only counts:
   a received string that update writes is unique, D3), and sendToApp runs for each subscription of this moment, at once. */
int fmn_port_send(const char *port, fmn_hv v) {
  int i;
  fmn_mgr *g;
  fmn_word w;
  fmn_ref subs, l;
  if (v == NULL) return fmn_port_fail(FMN_E_INVALID, "fmn_port_send: no value%s", NULL);
  if (fmn_ports_stopped) { FMN_RC_DROP(v); return fmn_port_fail(FMN_E_STOPPED, "fmn_port_send: the program has ended%s", NULL); }
  if (!fmn_hv_sealed(v)) { FMN_RC_DROP(v); return fmn_port_fail(FMN_E_INVALID, "fmn_port_send: the value is an unsealed array, object or string%s", NULL); }
  i = fmn_port_find(port, FMN_MGR_PORT_IN);
  if (i < 0) { FMN_RC_DROP(v); return fmn_port_fail(FMN_E_NO_PORT, "there is no incoming port `%s`", port); }
  g = &fmn_mgrs[i];
  if (!fmn_port_decoders[i](v, &w)) {
    int rc = fmn_pd_refuse("", fmn_port_descs[i], v);
    FMN_RC_DROP(v);
    return rc;
  }
  FMN_RC_DROP(v);
  subs = g->port_subs;
  FMN_RC_DUP(subs);                                         /* the list of this moment, as Elm's loop over `subs` */
  for (l = subs; l->tag == 1u; l = ((fmn_sched_cell *)l)->tail) {
    if (g->port_ref) FMN_RC_DUP(w.p);
    fmn_app_send_fn(fmn_ap1(((fmn_sched_cell *)l)->head, g->port_ref ? 1u : 0u, w));
  }
  FMN_RC_DROP(subs);
  if (g->port_ref) FMN_RC_DROP(w.p);
  return FMN_OK;
}

int fmn_port_send_json(const char *port, const char *text, size_t n) {
  fmn_hv v;
  if (fmn_ports_stopped) return fmn_port_fail(FMN_E_STOPPED, "fmn_port_send_json: the program has ended%s", NULL);
  if (fmn_port_find(port, FMN_MGR_PORT_IN) < 0) return fmn_port_fail(FMN_E_NO_PORT, "there is no incoming port `%s`", port);
  if (text == NULL || !fmn_utf8_valid(text, n)) return fmn_port_fail(FMN_E_INVALID, "fmn_port_send_json: the text is not valid UTF-8%s", NULL);
  v = fmn_hv_from_json(text, n);
  if (v == NULL) {                                          /* Json.Decode.decodeString's error (L27) */
    fmn_ref s = fmn_str_new(n > 0 ? text : "", (int64_t)n), e = fmn_jd_failure(fmn_str_new("This is not valid JSON! Syntax error", 36), s);
    fmn_sb b;
    fmn_sb_init(&b);
    fmn_ets(&b, e);
    fmn_port_fail_n(FMN_E_DECODE, b.p, (size_t)b.n);
    free(b.p);
    FMN_RC_DROP(e); FMN_RC_DROP(s);
    return FMN_E_DECODE;
  }
  return fmn_port_send(port, v);
}

/* the end of the program (after fmn_platform_teardown): every later call returns FMN_E_STOPPED */
static FMN_UNUSED void fmn_ports_stop(void) {
  int i;
  fmn_ports_stopped = 1;
  for (i = 0; i < FMN_MAX_MGR; i++) { fmn_port_subs_unref(fmn_port_out_subs[i]); fmn_port_out_subs[i] = NULL; }
  free(fmn_port_err_text); fmn_port_err_text = NULL;
}

/* ---- the test runner (workertests' harness; D-fx-4): one subscriber per outgoing port prints `<port>: <JSON>` on stdout (a String
        on a port named `output` as its text), and the lines `<port> <JSON>` of the file FMN_PORTS_IN are sent after init. A value
        that does not fit is Elm's crash 4 (the second line is errorToString where Elm's debug mode prints [object Object]: a recorded
        deviation) and exit 1, as node exits on the uncaught exception. ---- */

static void fmn_runner_print(void *env, fmn_hv v) {
  const char *name = (const char *)env;
  if (v->tag == FMN_TAG_STRING && strcmp(name, "output") == 0) {
    fwrite(FMN_STR(v)->data, 1, (size_t)FMN_STR(v)->len, stdout); fputc('\n', stdout);
  } else {
    size_t n;
    char *j = fmn_hv_to_json(v, &n);
    fputs(name, stdout); fputs(": ", stdout);
    fwrite(j, 1, n, stdout); fputc('\n', stdout);
    free(j);
  }
}

static FMN_UNUSED void fmn_runner_start(void) {
  const char *path = getenv("FMN_PORTS_IN");
  FILE *f;
  char *line = NULL;
  size_t cap = 0;
  ssize_t got;
  int i;
  for (i = 0; i < fmn_nmgr; i++) if (fmn_mgrs[i].kind == FMN_MGR_PORT_OUT) fmn_port_subscribe(fmn_mgrs[i].name, fmn_runner_print, (void *)fmn_mgrs[i].name);
  if (path == NULL || *path == 0) return;
  f = fopen(path, "r");
  if (f == NULL) { fprintf(stderr, "FMN_PORTS_IN: cannot open %s\n", path); exit(1); }
  while ((got = getline(&line, &cap, f)) > 0) {
    size_t n = (size_t)got;
    char *sp;
    fmn_hv v;
    int rc;
    while (n > 0 && (line[n - 1] == '\n' || line[n - 1] == '\r')) line[--n] = 0;
    if (n == 0) continue;
    sp = strchr(line, ' ');
    if (sp == NULL) { fprintf(stderr, "FMN_PORTS_IN: no JSON on the line: %s\n", line); exit(1); }
    *sp = 0;
    v = fmn_hv_from_json(sp + 1, strlen(sp + 1));
    if (v == NULL) { fprintf(stderr, "FMN_PORTS_IN: not JSON: %s\n", sp + 1); exit(1); }
    rc = fmn_port_send(line, v);
    if (rc == FMN_E_DECODE) {
      fflush(stdout);
      fprintf(stderr, "Trying to send an unexpected type of value through port `%s`:\n%s\n", line, fmn_port_error());
      exit(1);
    }
    if (rc != FMN_OK) { fflush(stdout); fprintf(stderr, "%s\n", fmn_port_error()); exit(1); }
  }
  free(line);
  fclose(f);
}

#else /* a program without ports (flags only): the same interface, every port is absent */

int fmn_port_subscribe(const char *port, fmn_port_fn fn, void *env) { (void)fn; (void)env; return fmn_port_fail(FMN_E_NO_PORT, "there is no outgoing port `%s`", port); }
int fmn_port_unsubscribe(const char *port, fmn_port_fn fn, void *env) { (void)fn; (void)env; return fmn_port_fail(FMN_E_NO_PORT, "there is no outgoing port `%s`", port); }
int fmn_port_send(const char *port, fmn_hv v) { if (v != NULL) FMN_RC_DROP(v); return fmn_port_fail(FMN_E_NO_PORT, "there is no incoming port `%s`", port); }
int fmn_port_send_json(const char *port, const char *text, size_t n) { (void)text; (void)n; return fmn_port_fail(FMN_E_NO_PORT, "there is no incoming port `%s`", port); }

#endif /* FMN_SCHED_H */
