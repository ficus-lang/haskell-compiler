/* fmn_ports_fmn.h -- the payloads of Firmiana at the host interface (effects slices E3c and E3d; docs/E3-PORTS-DESIGN.md D5, D6, D9,
 * D10) and the walks of a host value that do not recurse (E3A-REVIEW F2). Emitted between runtime/fmn_ports_api.h and
 * runtime/fmn_ports.h, only into programs that have ports or flags; runtime/fmn_json.h is unchanged, so the C of every other program
 * is unchanged too.
 *
 * Two node kinds exist only on the host's side of the boundary; the program never sees them:
 *   JUINT   {u64}: an integer above 2^63 - 1 (D5). Made by fmn_hv_uint, by the Word64 encoder and by the JSON text adapter for an
 *           integer literal in (2^63 - 1, 2^64 - 1]. A Word64 decoder takes it exactly, a Float decoder as the double it parses to,
 *           every other decoder refuses it as it refuses the double (an Int is below 2^63, L21); inside a Json.Value payload it becomes
 *           that double (fmn_pv_plain), so Json.Decode results do not change.
 *   HV_VEC  {vec, n, elem}: a raw vector of n numbers of one element kind (D9). It holds the program's Vector itself (vec,
 *           counted), whose elements are stored at their natural width (G30; before G30 the narrow kinds were staged in the node and
 *           narrowed or widened once, D10): zero copy both ways for every kind. A Vector port takes such a node only of its own
 *           element kind; inside a Json.Value payload it becomes an array of numbers.
 *
 * Depth (F2): the JSON text parser of the host, the JSON writer (fmn_hv_to_json, the value in an error text) and the conversion of a
 * Json.Value payload keep their own stack of open containers, so no depth exits or overflows the C stack. An error text stops
 * printing the refused value after FMN_PORTS_ERR_BUDGET bytes and ends it with `...` (Elm's text is unchanged below that size).
 */

#define FMN_TAG_JUINT   0xFFEBu     /* an integer in (2^63 - 1, 2^64 - 1] (host side only) */
#define FMN_TAG_HV_VEC  0xFFECu     /* a raw vector of numbers (host side only) */

#ifndef FMN_PORTS_ERR_BUDGET
#define FMN_PORTS_ERR_BUDGET 1048576
#endif

typedef struct { fmn_hdr h; uint64_t u; } fmn_juint;
typedef struct { fmn_hdr h; fmn_ref vec; int64_t n; uint32_t elem; uint32_t spare; } fmn_hvvec;

/* the number of JUINT and HV_VEC nodes ever made: while it is 0 a Json.Value payload cannot hold one, and is not walked
   (never decremented: after the first such node every Json.Value payload is walked once; results are the same, performance only) */
static uint64_t fmn_hv_specials;

static const unsigned char fmn_el_size[10] = { 1, 2, 4, 8, 1, 2, 4, 8, 4, 8 };
static const char *const fmn_el_name[10] = { "INT8", "INT16", "INT32", "INT", "WORD8", "WORD16", "WORD32", "WORD64", "FLOAT32", "FLOAT" };

static int fmn_hv_int_of(fmn_ref v, int64_t *out);         /* runtime/fmn_ports.h (Json.Decode.int's rule, L21) */

/* ---- JUINT and the sized numbers (D5) ---- */

static fmn_ref fmn_pv_juint(uint64_t u) {
  fmn_juint *o = (fmn_juint *)fmn_alloc(sizeof(fmn_juint), FMN_TAG_JUINT, 0);
  o->u = u;
  fmn_hv_specials++;
  return &o->h;
}

fmn_hv fmn_hv_uint(uint64_t u) { return u <= (uint64_t)INT64_MAX ? fmn_json_int((int64_t)u) : fmn_pv_juint(u); }

/* a whole number in [0, 2^64): an Int node that is not negative, a JUINT, or a Float node that is a whole number in range */
static int fmn_pv_uint_of(fmn_ref v, uint64_t *out) {
  if (v->tag == FMN_TAG_JINT) { int64_t i = ((fmn_jint *)v)->i; if (i < 0) return 0; *out = (uint64_t)i; return 1; }
  if (v->tag == FMN_TAG_JUINT) { *out = ((fmn_juint *)v)->u; return 1; }
  if (v->tag == FMN_TAG_JFLOAT) {
    double x = ((fmn_jfloat *)v)->d;
    if (x >= 0.0 && x < 18446744073709551616.0 && x == (double)(uint64_t)x) { *out = (uint64_t)x; return 1; }
  }
  return 0;
}

int fmn_hv_get_uint(fmn_hv v, uint64_t *out) {
  uint64_t u;
  if (v == NULL || out == NULL || !fmn_pv_uint_of(v, &u)) return FMN_E_INVALID;
  *out = u;
  return FMN_OK;
}

/* the range of a narrow integer type by its description character (Firmiana.Mono.PortFmn) */
static int fmn_pv_range(char d, int64_t *lo, int64_t *hi, const char **what) {
  switch (d) {
  case 'c': *lo = -128; *hi = 127; *what = "an INT8 (a whole number from -128 to 127)"; return 1;
  case 'h': *lo = -32768; *hi = 32767; *what = "an INT16 (a whole number from -32768 to 32767)"; return 1;
  case 'n': *lo = -2147483647 - 1; *hi = 2147483647; *what = "an INT32 (a whole number from -2147483648 to 2147483647)"; return 1;
  case 'C': *lo = 0; *hi = 255; *what = "a WORD8 (a whole number from 0 to 255)"; return 1;
  case 'H': *lo = 0; *hi = 65535; *what = "a WORD16 (a whole number from 0 to 65535)"; return 1;
  case 'N': *lo = 0; *hi = 4294967295; *what = "a WORD32 (a whole number from 0 to 4294967295)"; return 1;
  default: return 0;
  }
}

/* the decoders of the generated code (out: the 8 byte slot of the type) */
static FMN_UNUSED int fmn_pv_int_in(fmn_ref j, char d, int64_t *out) {
  int64_t x, lo, hi;
  const char *what;
  if (!fmn_pv_range(d, &lo, &hi, &what) || !fmn_hv_int_of(j, &x) || x < lo || x > hi) return 0;
  *out = x;
  return 1;
}

static FMN_UNUSED int fmn_pv_u64_in(fmn_ref j, int64_t *out) {
  uint64_t u;
  if (!fmn_pv_uint_of(j, &u)) return 0;
  *out = (int64_t)u;                                        /* the bits (runtime/fmn_sized.h) */
  return 1;
}

/* Float32.fromFloat of the number's double (D5): out of range is an infinity, not a failure */
static FMN_UNUSED int fmn_pv_f32_in(fmn_ref j, double *out) {
  double d;
  if (j->tag == FMN_TAG_JINT) d = (double)((fmn_jint *)j)->i;
  else if (j->tag == FMN_TAG_JFLOAT) d = ((fmn_jfloat *)j)->d;
  else if (j->tag == FMN_TAG_JUINT) d = (double)((fmn_juint *)j)->u;
  else return 0;
  *out = (double)(float)d;
  return 1;
}

static FMN_UNUSED fmn_ref fmn_pv_u64_out(int64_t bits) { return bits >= 0 ? fmn_json_int(bits) : fmn_pv_juint((uint64_t)bits); }

/* the slow path (fmn_pd_explain): NULL when the fast decoder takes v, else Elm's style of Error; d one of c h n C H N W g */
static fmn_ref fmn_pv_explain_sized(char d, fmn_ref v) {
  int64_t x, lo, hi;
  uint64_t u;
  const char *what;
  if (d == 'W') return fmn_pv_uint_of(v, &u) ? NULL : fmn_jd_expecting("a WORD64 (a whole number from 0 to 18446744073709551615)", v);
  if (d == 'g') return v->tag == FMN_TAG_JINT || v->tag == FMN_TAG_JFLOAT || v->tag == FMN_TAG_JUINT ? NULL : fmn_jd_expecting("a FLOAT", v);
  if (!fmn_pv_range(d, &lo, &hi, &what)) return NULL;
  return fmn_hv_int_of(v, &x) && x >= lo && x <= hi ? NULL : fmn_jd_expecting(what, v);
}

/* ---- raw vectors (D9, D10) ---- */

/* the element kind of a description character, or -1 when a Vector of that type does not cross raw */
static int fmn_pv_desc_el(char d) {
  switch (d) {
  case 'i': return FMN_EL_I64;  case 'f': return FMN_EL_F64;
  case 'c': return FMN_EL_I8;   case 'h': return FMN_EL_I16;  case 'n': return FMN_EL_I32;
  case 'C': return FMN_EL_U8;   case 'H': return FMN_EL_U16;  case 'N': return FMN_EL_U32;  case 'W': return FMN_EL_U64;
  case 'g': return FMN_EL_F32;
  default: return -1;
  }
}

/* a Vector of n elements of kind elem, without references, at the natural width of the kind (G30; runtime/fmn_vector.h
   fmn_vector_new, which a program may not contain) */
static fmn_ref fmn_pv_vector_new(int elem, int64_t n) {
  fmn_vector *v = (fmn_vector *)fmn_alloc(FMN_VECTOR_BYTES(n, fmn_el_size[elem]), FMN_TAG_VECTOR, 0);      /* H22-8: data padded */
  v->esize = fmn_el_size[elem]; v->spare = 0; v->len = n; v->cap = n; v->desc = NULL;
  return &v->h;
}

/* the raw node of vec (moved in) */
static fmn_hvvec *fmn_pv_hvvec_new(int elem, int64_t n, fmn_ref vec) {
  fmn_hvvec *h = (fmn_hvvec *)fmn_alloc(sizeof(fmn_hvvec), FMN_TAG_HV_VEC, 1);
  h->vec = vec; h->n = n; h->elem = (uint32_t)elem; h->spare = 0;
  fmn_hv_specials++;
  return h;
}

static int fmn_pv_count_ok(int elem, size_t n) {
  return elem >= FMN_EL_I8 && elem <= FMN_EL_F64 && n <= (SIZE_MAX / 2 - sizeof(fmn_vector) - sizeof(fmn_hvvec)) / 8u;
}

fmn_hv fmn_hv_vector_alloc(enum fmn_el elem, size_t n, void **data) {
  fmn_ref vec;
  if (data == NULL || !fmn_pv_count_ok((int)elem, n)) return NULL;
  vec = fmn_pv_vector_new((int)elem, (int64_t)n);
  *data = FMN_VECTOR(vec)->data;
  return &fmn_pv_hvvec_new((int)elem, (int64_t)n, vec)->h;
}

fmn_hv fmn_hv_vector_copy(enum fmn_el elem, const void *data, size_t n) {
  void *p;
  fmn_hv v;
  if (n > 0 && data == NULL) return NULL;
  v = fmn_hv_vector_alloc(elem, n, &p);
  if (v != NULL && n > 0) memcpy(p, data, n * fmn_el_size[elem]);
  return v;
}

const void *fmn_hv_vector(fmn_hv v, enum fmn_el *elem, size_t *n) {
  fmn_hvvec *h = (fmn_hvvec *)v;
  if (v == NULL || v->tag != FMN_TAG_HV_VEC) return NULL;
  if (elem != NULL) *elem = (enum fmn_el)h->elem;
  if (n != NULL) *n = (size_t)h->n;
  return (const void *)FMN_VECTOR(h->vec)->data;
}

/* the encoder of a Vector of fixed width numbers (vec borrowed; its elements are at the kind's natural width): the node holds it */
static FMN_UNUSED fmn_ref fmn_pv_vec_out(fmn_ref vec, int elem) {
  FMN_RC_DUP(vec);
  return &fmn_pv_hvvec_new(elem, FMN_VECTOR(vec)->len, vec)->h;
}

/* the decoder of a Vector of fixed width numbers from a raw node j (borrowed): 0 when its element kind is another one */
static FMN_UNUSED int fmn_pv_vec_in(fmn_ref j, int elem, fmn_ref *out) {
  fmn_hvvec *h = (fmn_hvvec *)j;
  if ((int)h->elem != elem) return 0;
  FMN_RC_DUP(h->vec); *out = h->vec;                       /* moved: unique once send releases the node (D3) */
  return 1;
}

/* element i of a raw node as a JSON number node (Json.Value's view) */
static fmn_ref fmn_pv_vec_node(fmn_hvvec *h, int64_t i) {
  const void *p = (const void *)FMN_VECTOR(h->vec)->data;
  switch (h->elem) {
  case FMN_EL_I8: return fmn_json_int(((const int8_t *)p)[i]);
  case FMN_EL_I16: return fmn_json_int(((const int16_t *)p)[i]);
  case FMN_EL_I32: return fmn_json_int(((const int32_t *)p)[i]);
  case FMN_EL_I64: return fmn_json_int(((const int64_t *)p)[i]);
  case FMN_EL_U8: return fmn_json_int(((const uint8_t *)p)[i]);
  case FMN_EL_U16: return fmn_json_int(((const uint16_t *)p)[i]);
  case FMN_EL_U32: return fmn_json_int(((const uint32_t *)p)[i]);
  case FMN_EL_U64: { uint64_t u = ((const uint64_t *)p)[i]; return u <= (uint64_t)INT64_MAX ? fmn_json_int((int64_t)u) : fmn_json_float((double)u); }
  case FMN_EL_F32: return fmn_json_float(((const float *)p)[i]);
  default: return fmn_json_float(((const double *)p)[i]);
  }
}

/* ---- walks without recursion (F2) ---- */

typedef struct { fmn_ref c; int64_t i, n; fmn_ref out; } fmn_pv_frame;
typedef struct { fmn_pv_frame *f; size_t n, cap; } fmn_pv_stack;

static fmn_pv_frame *fmn_pv_push(fmn_pv_stack *s, fmn_ref c, int64_t n) {
  if (s->n == s->cap) {
    s->cap = s->cap == 0 ? 64 : s->cap * 2;
    s->f = (fmn_pv_frame *)realloc(s->f, s->cap * sizeof(fmn_pv_frame));
    if (s->f == NULL) fmn_oom();
  }
  s->f[s->n].c = c; s->f[s->n].i = 0; s->f[s->n].n = n; s->f[s->n].out = NULL;
  return &s->f[s->n++];
}

static int fmn_pv_is_container(fmn_ref v) { return v->tag == FMN_TAG_VEC_REF || v->tag == FMN_TAG_JOBJ; }
static int64_t fmn_pv_len(fmn_ref c) { return c->tag == FMN_TAG_JOBJ ? fmn_json_len(((fmn_jobj *)c)->keys) : fmn_json_len(c); }
static fmn_ref fmn_pv_item(fmn_ref c, int64_t i) { return c->tag == FMN_TAG_JOBJ ? fmn_json_at(((fmn_jobj *)c)->vals, i) : fmn_json_at(c, i); }

/* a host leaf as Json.Decode sees it (owned), or NULL when it is one already */
static fmn_ref fmn_pv_plain_leaf(fmn_ref v) {
  if (v->tag == FMN_TAG_JUINT) return fmn_json_float((double)((fmn_juint *)v)->u);
  if (v->tag == FMN_TAG_HV_VEC) {
    fmn_hvvec *h = (fmn_hvvec *)v;
    fmn_ref r = fmn_ja_new(h->n, FMN_TAG_VEC_REF);
    int64_t i;
    for (i = 0; i < h->n; i++) fmn_ja_data(r)[i].p = fmn_pv_vec_node(h, i);
    return r;
  }
  return NULL;
}

/* a frame's child i is r (owned; NULL: the child unchanged): the frame's copy is made at the first change */
static void fmn_pv_plain_put(fmn_pv_frame *f, fmn_ref r) {
  if (r == NULL && f->out == NULL) return;
  if (f->out == NULL) {
    int64_t k;
    f->out = fmn_ja_new(f->n, FMN_TAG_VEC_REF);
    for (k = 0; k < f->i; k++) { fmn_ref x = fmn_pv_item(f->c, k); FMN_RC_DUP(x); fmn_ja_data(f->out)[k].p = x; }
  }
  if (r == NULL) { r = fmn_pv_item(f->c, f->i); FMN_RC_DUP(r); }
  fmn_ja_data(f->out)[f->i].p = r;
}

/* the Json.Value of a payload (v borrowed; owned result): v itself unless it holds a JUINT or a raw vector node, else a copy of the
   containers on the way to them, with those nodes converted */
static FMN_UNUSED fmn_ref fmn_pv_plain(fmn_ref v) {
  fmn_pv_stack s = { NULL, 0, 0 };
  fmn_ref r = NULL;
  if (fmn_hv_specials == 0 || !fmn_pv_is_container(v)) {
    r = fmn_hv_specials == 0 ? NULL : fmn_pv_plain_leaf(v);
    if (r == NULL) { FMN_RC_DUP(v); r = v; }
    return r;
  }
  fmn_pv_push(&s, v, fmn_pv_len(v));
  for (;;) {
    fmn_pv_frame *f = &s.f[s.n - 1];
    if (f->i < f->n) {
      fmn_ref c = fmn_pv_item(f->c, f->i);
      if (fmn_pv_is_container(c)) { fmn_pv_push(&s, c, fmn_pv_len(c)); continue; }
      fmn_pv_plain_put(f, fmn_pv_plain_leaf(c));
      f->i++;
      continue;
    }
    r = f->out;                                            /* this container done: its copy, or NULL when unchanged */
    if (r != NULL && f->c->tag == FMN_TAG_JOBJ) { fmn_ref k = ((fmn_jobj *)f->c)->keys; FMN_RC_DUP(k); r = fmn_json_obj_new(k, r); }
    if (--s.n == 0) break;
    f = &s.f[s.n - 1];
    fmn_pv_plain_put(f, r);
    f->i++;
  }
  free(s.f);
  if (r == NULL) { FMN_RC_DUP(v); r = v; }
  return r;
}

/* JSON.stringify(v, null, indent) of a host value; stops after `budget` bytes (the last item may pass it) with `...`: 0 then, else 1 */
static void fmn_pv_put_leaf(fmn_sb *b, fmn_ref v) {
  if (v->tag == FMN_TAG_JUINT) { char buf[24]; snprintf(buf, sizeof buf, "%llu", (unsigned long long)((fmn_juint *)v)->u); fmn_sb_puts(b, buf); }
  else fmn_json_put(b, v, 0, 0);                            /* a leaf: null, a Bool, a number, a string */
}

static void fmn_pv_put_el(fmn_sb *b, fmn_hvvec *h, int64_t i) {
  const void *p = (const void *)FMN_VECTOR(h->vec)->data;
  char buf[32];
  double d;
  switch (h->elem) {
  case FMN_EL_I8: fmn_sb_int(b, ((const int8_t *)p)[i]); return;
  case FMN_EL_I16: fmn_sb_int(b, ((const int16_t *)p)[i]); return;
  case FMN_EL_I32: fmn_sb_int(b, ((const int32_t *)p)[i]); return;
  case FMN_EL_I64: fmn_sb_int(b, ((const int64_t *)p)[i]); return;
  case FMN_EL_U8: fmn_sb_int(b, ((const uint8_t *)p)[i]); return;
  case FMN_EL_U16: fmn_sb_int(b, ((const uint16_t *)p)[i]); return;
  case FMN_EL_U32: fmn_sb_int(b, ((const uint32_t *)p)[i]); return;
  case FMN_EL_U64: snprintf(buf, sizeof buf, "%llu", (unsigned long long)((const uint64_t *)p)[i]); fmn_sb_puts(b, buf); return;
  case FMN_EL_F32: d = ((const float *)p)[i]; break;
  default: d = ((const double *)p)[i]; break;
  }
  if (d != d || d > 1.7976931348623157e308 || d < -1.7976931348623157e308) fmn_sb_puts(b, "null");   /* L20 */
  else fmn_sb_float(b, d);
}

static void fmn_pv_newline(fmn_sb *b, int64_t spaces) {
  fmn_sb_putn(b, "\n", 1);
  while (spaces >= 16) { fmn_sb_putn(b, "                ", 16); spaces -= 16; }
  if (spaces > 0) fmn_sb_putn(b, "                ", spaces);
}

static int fmn_pv_put(fmn_sb *b, fmn_ref v, int64_t indent, int64_t budget) {
  fmn_pv_stack s = { NULL, 0, 0 };
  int ok = 1;
  if (!fmn_pv_is_container(v) && v->tag != FMN_TAG_HV_VEC) { fmn_pv_put_leaf(b, v); return 1; }
  for (;;) {
    fmn_ref c;
    fmn_pv_frame *f;
    if (v != NULL) {                                       /* open a container (or a raw vector) */
      int64_t n = v->tag == FMN_TAG_HV_VEC ? ((fmn_hvvec *)v)->n : fmn_pv_len(v);
      if (n == 0) fmn_sb_puts(b, v->tag == FMN_TAG_JOBJ ? "{}" : "[]");
      else { fmn_sb_putn(b, v->tag == FMN_TAG_JOBJ ? "{" : "[", 1); fmn_pv_push(&s, v, n); }
      v = NULL;
      if (s.n == 0) break;
    }
    if (b->n > budget) { fmn_sb_puts(b, "..."); ok = 0; break; }
    f = &s.f[s.n - 1];
    if (f->i >= f->n) {                                    /* close it */
      if (indent > 0) fmn_pv_newline(b, indent * (int64_t)(s.n - 1));
      fmn_sb_putn(b, f->c->tag == FMN_TAG_JOBJ ? "}" : "]", 1);
      if (--s.n == 0) break;
      continue;
    }
    if (f->i > 0) fmn_sb_putn(b, ",", 1);
    if (indent > 0) fmn_pv_newline(b, indent * (int64_t)s.n);
    if (f->c->tag == FMN_TAG_HV_VEC) { fmn_pv_put_el(b, (fmn_hvvec *)f->c, f->i++); continue; }
    if (f->c->tag == FMN_TAG_JOBJ) {
      fmn_json_put_string(b, fmn_json_at(((fmn_jobj *)f->c)->keys, f->i));
      fmn_sb_puts(b, indent > 0 ? ": " : ":");
    }
    c = fmn_pv_item(f->c, f->i++);
    if (fmn_pv_is_container(c) || c->tag == FMN_TAG_HV_VEC) v = c;
    else fmn_pv_put_leaf(b, c);
  }
  free(s.f);
  return ok;
}

/* ---- JSON.parse for the host (D8): runtime/fmn_json.h's leaves and rules, its own stack of open containers (no depth limit), and
        an integer literal in (2^63 - 1, 2^64 - 1] as a JUINT (D5) ---- */

static fmn_ref fmn_pv_parse_number(fmn_json_in *in) {
  const unsigned char *s = in->p, *q;
  fmn_ref r = fmn_json_parse_number(in);
  uint64_t u = 0;
  if (r == NULL || r->tag != FMN_TAG_JFLOAT || in->p - s > 20) return r;
  for (q = s; q < in->p; q++) {                            /* only digits: a whole number without sign, fraction or exponent */
    uint64_t dgt;
    if (*q < '0' || *q > '9') return r;
    dgt = (uint64_t)(*q - '0');
    if (u > (UINT64_MAX - dgt) / 10u) return r;            /* 2^64 or more: the double */
    u = u * 10u + dgt;
  }
  FMN_RC_DROP(r);
  return fmn_pv_juint(u);
}

typedef struct { int object; fmn_ref *ks, *vs, key; int64_t n, cap; } fmn_pv_open;

static void fmn_pv_open_drop(fmn_pv_open *o) {
  int64_t i;
  for (i = 0; i < o->n; i++) { if (o->object) FMN_RC_DROP(o->ks[i]); FMN_RC_DROP(o->vs[i]); }
  if (o->key != NULL) FMN_RC_DROP(o->key);
  free(o->ks); free(o->vs);
}

/* after `{` or `,` in an object: the key and the colon (0 when they are not there) */
static int fmn_pv_parse_key(fmn_json_in *in, fmn_pv_open *o) {
  fmn_json_ws(in);
  if (in->p >= in->end || *in->p != '"') return 0;
  in->p++;
  o->key = fmn_json_parse_string(in);
  if (o->key == NULL) return 0;
  fmn_json_ws(in);
  if (in->p >= in->end || *in->p != ':') return 0;
  in->p++;
  return 1;
}

static fmn_ref fmn_pv_parse_value(fmn_json_in *in) {
  fmn_pv_open *st = NULL;
  size_t n = 0, cap = 0;
  fmn_ref v = NULL;
  for (;;) {
    /* a value: a leaf in v, or a container opened on the stack */
    fmn_json_ws(in);
    if (in->p >= in->end) goto fail;
    switch (*in->p) {
    case '{': case '[': {
      int object = *in->p == '{';
      in->p++;
      if (n == cap) { cap = cap == 0 ? 16 : cap * 2; st = (fmn_pv_open *)realloc(st, cap * sizeof(fmn_pv_open)); if (st == NULL) fmn_oom(); }
      memset(&st[n], 0, sizeof(fmn_pv_open));
      st[n++].object = object;
      fmn_json_ws(in);
      if (in->p < in->end && *in->p == (object ? '}' : ']')) { in->p++; v = NULL; break; }   /* empty: closed below */
      if (object && !fmn_pv_parse_key(in, &st[n - 1])) goto fail;
      continue; }
    case '"': in->p++; v = fmn_json_parse_string(in); if (v == NULL) goto fail; break;
    case 't': if (in->end - in->p >= 4 && memcmp(in->p, "true", 4) == 0) { in->p += 4; v = fmn_json_bool(1); break; } goto fail;
    case 'f': if (in->end - in->p >= 5 && memcmp(in->p, "false", 5) == 0) { in->p += 5; v = fmn_json_bool(0); break; } goto fail;
    case 'n': if (in->end - in->p >= 4 && memcmp(in->p, "null", 4) == 0) { in->p += 4; v = fmn_json_null(); break; } goto fail;
    default: v = fmn_pv_parse_number(in); if (v == NULL) goto fail; break;
    }
    /* v done (NULL: the empty container on top of the stack); store it and close what ends here */
    for (;;) {
      fmn_pv_open *o;
      if (v == NULL) {                                     /* the container on top is complete: build it */
        fmn_pv_open *t = &st[--n];
        int64_t i;
        if (t->object) v = fmn_json_obj_build(t->ks, t->vs, t->n);
        else { v = fmn_ja_new(t->n, FMN_TAG_VEC_REF); for (i = 0; i < t->n; i++) fmn_ja_data(v)[i].p = t->vs[i]; }
        free(t->ks); free(t->vs);
      }
      if (n == 0) { free(st); return v; }
      o = &st[n - 1];
      if (o->n == o->cap) {
        o->cap = o->cap == 0 ? 8 : o->cap * 2;
        o->vs = (fmn_ref *)realloc(o->vs, (size_t)o->cap * sizeof(fmn_ref));
        if (o->vs == NULL) fmn_oom();
        if (o->object) { o->ks = (fmn_ref *)realloc(o->ks, (size_t)o->cap * sizeof(fmn_ref)); if (o->ks == NULL) fmn_oom(); }
      }
      if (o->object) { o->ks[o->n] = o->key; o->key = NULL; }
      o->vs[o->n++] = v;
      v = NULL;
      fmn_json_ws(in);
      if (in->p < in->end && *in->p == ',') {
        in->p++;
        if (o->object && !fmn_pv_parse_key(in, o)) goto fail;
        break;                                             /* the next value */
      }
      if (in->p < in->end && *in->p == (o->object ? '}' : ']')) { in->p++; continue; }   /* v = NULL: close o */
      goto fail;
    }
  }
fail:
  if (v != NULL) FMN_RC_DROP(v);
  while (n > 0) fmn_pv_open_drop(&st[--n]);
  free(st);
  return NULL;
}
