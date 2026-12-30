/* DOM-a (docs/DOM-DESIGN.md): the virtual DOM of elm/virtual-dom (and so of elm/html and elm/svg) as heap objects, and `toHtml`,
   the HTML a browser's serializer gives for the DOM that Elm's _VirtualDom_render builds from a node (innerHTML of its parent).
   Needs the closure runtime, fmn_jsarray.h, fmn_ustring.h and fmn_json.h (property values are Json values); emitted only into
   programs that use a fmn_vdom_ function.

   Objects (header, then the reference fields packed, then scalars: the generic release and the FMN_DROP_ALL check walk the first
   nptr reference words; offsets are asserted below, also for wasm32):
     TEXT    { text }                                    the text (a String)
     NODE    { tag, ns, facts, kids ; desc }             ns: a String, "" for none; kids: JsArray of nodes; desc: Elm's descendantsCount
     KEYED   { tag, ns, facts, kids, keys ; desc }       keys: JsArray of Strings, parallel to kids
     TAGGER  { tagger, node ; desc, cin, cout }          Html.map: the function and the class codes of its argument and result
     THUNK   { node, func, refargs.. ; nargs, codes, words }   Html.Lazy: node is the cache (fmn_nul0 until forced); the reference
                                                         arguments packed after func, the others in words[i]; codes[i] says which
     CUSTOM  reserved (only package kernels build one; none on the C path yet)
     FACT    { key, value [, tagger] ; kind, cin, cout } an Attribute: kind EVENT 0, STYLE 1, PROP 2, ATTR 3, ATTR_NS 4 (Elm's order);
                                                         value: a Handler (EVENT), a String (STYLE, ATTR), a Json value (PROP), an
                                                         NSVAL (ATTR_NS); an EVENT mapped by mapAttribute holds the function (3 refs)
     FACTS   { keys, vals }                              Elm's organized facts: one JS object in JS order (keys that are array
                                                         indices first, ascending, then insertion order; a repeated key keeps its
                                                         place, the last value wins). A property maps to its Json value; a category
                                                         ("a0" events, "a1" styles, "a3" attributes, "a4" namespaced) to a MAP.
     MAP     { keys, vals ; kind }                       a category of facts, the same order rule; vals: Strings (styles,
                                                         attributes), NSVALs, or the EVENT FACTs themselves
     NSVAL   { ns, value }
     EVH     { handler, first, second, message, stop, prevent ; cmsg }   DOM-c: an event of a browser program (the overlay's `on`,
                                                         overlay/FmnOverlayBrowser.elm): the Handler and Elm functions that read its
                                                         decoded value (Tuple.first and Tuple.second; the Custom record's fields),
                                                         so C never needs those layouts; cmsg: the class code of msg
   Ownership: every kernel BORROWS its reference arguments (it counts what it keeps) except fmn_vdom_lazy, which CONSUMES the
   arguments it stores (`b` then `o..` in Firmiana.Mono.VDom); the results are owned. */

#define FMN_TAG_VD_TEXT    0xFFA0u
#define FMN_TAG_VD_NODE    0xFFA1u
#define FMN_TAG_VD_KEYED   0xFFA2u
#define FMN_TAG_VD_CUSTOM  0xFFA3u
#define FMN_TAG_VD_TAGGER  0xFFA4u
#define FMN_TAG_VD_THUNK   0xFFA5u
#define FMN_TAG_VD_FACT    0xFFA6u
#define FMN_TAG_VD_FACTS   0xFFA7u
#define FMN_TAG_VD_MAP     0xFFA8u
#define FMN_TAG_VD_NSVAL   0xFFA9u
#define FMN_TAG_VD_EVH     0xFFAAu

enum { FMN_VD_EVENT, FMN_VD_STYLE, FMN_VD_PROP, FMN_VD_ATTR, FMN_VD_ATTR_NS };
#define FMN_VD_LAZY_MAX 8

typedef struct fmn_vdom_text_o { fmn_hdr h; fmn_ref text; } fmn_vdom_text_o;
typedef struct fmn_vdom_node_o { fmn_hdr h; fmn_ref tag; fmn_ref ns; fmn_ref facts; fmn_ref kids; fmn_ref keys; int64_t desc; } fmn_vdom_node_o;
typedef struct fmn_vdom_tagger { fmn_hdr h; fmn_ref tagger; fmn_ref node; int64_t desc; char cin, cout; } fmn_vdom_tagger;
typedef struct fmn_vdom_thunk { fmn_hdr h; fmn_ref node; fmn_ref func; fmn_ref refs[FMN_VD_LAZY_MAX];
                              uint32_t nargs; char codes[FMN_VD_LAZY_MAX + 1]; fmn_word words[FMN_VD_LAZY_MAX]; } fmn_vdom_thunk;
typedef struct fmn_vdom_fact { fmn_hdr h; fmn_ref key; fmn_ref value; fmn_ref tagger; uint8_t kind; char cin, cout; } fmn_vdom_fact;
typedef struct fmn_vdom_facts { fmn_hdr h; fmn_ref keys; fmn_ref vals; } fmn_vdom_facts;
typedef struct fmn_vdom_map_o { fmn_hdr h; fmn_ref keys; fmn_ref vals; uint8_t kind; } fmn_vdom_map_o;
typedef struct fmn_vdom_nsval { fmn_hdr h; fmn_ref ns; fmn_ref value; } fmn_vdom_nsval;
typedef struct fmn_vdom_evh { fmn_hdr h; fmn_ref handler; fmn_ref first; fmn_ref second; fmn_ref message; fmn_ref stop; fmn_ref prevent; char cmsg; } fmn_vdom_evh;

#define FMN_VD_REF_AT(T, f, k) FMN_STATIC_ASSERT(offsetof(T, f) == sizeof(fmn_hdr) + (k) * sizeof(fmn_ref), vd_##T##_##f)
FMN_VD_REF_AT(fmn_vdom_text_o, text, 0);
FMN_VD_REF_AT(fmn_vdom_node_o, keys, 4);
FMN_VD_REF_AT(fmn_vdom_tagger, node, 1);
FMN_VD_REF_AT(fmn_vdom_thunk, refs, 2);
FMN_VD_REF_AT(fmn_vdom_fact, tagger, 2);
FMN_VD_REF_AT(fmn_vdom_facts, vals, 1);
FMN_VD_REF_AT(fmn_vdom_map_o, vals, 1);
FMN_VD_REF_AT(fmn_vdom_nsval, value, 1);
FMN_VD_REF_AT(fmn_vdom_evh, prevent, 5);

#define FMN_VD_NODE(r)  ((fmn_vdom_node_o *)(r))
#define FMN_VD_THUNK(r) ((fmn_vdom_thunk *)(r))
#define FMN_VD_FACT(r)  ((fmn_vdom_fact *)(r))
#define FMN_VD_MAPO(r)  ((fmn_vdom_map_o *)(r))

/* static strings: the empty namespace and the category keys of the facts object (Elm's 'a__1_EVENT' .. 'a__1_ATTR_NS') */
typedef struct FMN_ALIAS fmn_vdom_sstr { fmn_hdr h; int64_t len; int64_t units; char *data; char bytes[4]; } fmn_vdom_sstr;
static fmn_vdom_sstr fmn_vdom_strs[6] = {
  { { FMN_IMMORTAL, FMN_TAG_STRING, 0, 0 }, 0, 0, fmn_vdom_strs[0].bytes, "" },
  { { FMN_IMMORTAL, FMN_TAG_STRING, 0, 0 }, 2, 2, fmn_vdom_strs[1].bytes, "a0" }, { { FMN_IMMORTAL, FMN_TAG_STRING, 0, 0 }, 2, 2, fmn_vdom_strs[2].bytes, "a1" },
  { { FMN_IMMORTAL, FMN_TAG_STRING, 0, 0 }, 2, 2, fmn_vdom_strs[3].bytes, "a2" }, { { FMN_IMMORTAL, FMN_TAG_STRING, 0, 0 }, 2, 2, fmn_vdom_strs[4].bytes, "a3" },
  { { FMN_IMMORTAL, FMN_TAG_STRING, 0, 0 }, 2, 2, fmn_vdom_strs[5].bytes, "a4" } };
static fmn_ref fmn_vdom_sstr_ref(int i) { fmn_ref r = &fmn_vdom_strs[i].h; FMN_RC_DUP(r); return r; }

static fmn_ref fmn_vdom_str(const char *s) { return fmn_str_new(s, (int64_t)strlen(s)); }
static int fmn_vdom_streq(fmn_ref s, const char *c) { size_t n = strlen(c); return FMN_STR(s)->len == (int64_t)n && memcmp(FMN_STR(s)->data, c, n) == 0; }
static int fmn_vdom_lower(int c) { return c >= 'A' && c <= 'Z' ? c + 32 : c; }
static int fmn_vdom_ieq(const char *a, int64_t n, const char *c) {       /* ASCII case-insensitive equality with a C string */
  int64_t i;
  if ((int64_t)strlen(c) != n) return 0;
  for (i = 0; i < n; i++) if (fmn_vdom_lower((unsigned char)a[i]) != fmn_vdom_lower((unsigned char)c[i])) return 0;
  return 1;
}

/* ---- the lists of the arguments: List (Attribute msg), List (Node msg), List (String, Node msg): cons cells { head, tail }; a tuple
   element is boxed (FMN_TAG_BOX, its two references flattened: { key, node }) ---- */
typedef struct FMN_ALIAS fmn_vdom_cell2 { fmn_hdr h; fmn_ref f0; fmn_ref f1; } fmn_vdom_cell2;
static int64_t fmn_vdom_list_len(fmn_ref l) {
  int64_t n = 0;
  for (; l->tag != 0u; l = ((fmn_vdom_cell2 *)l)->f1) n++;
  return n;
}

/* ---- JavaScript conversions of Json values (ToString, ToNumber, ToBoolean) ---- */
static int fmn_vdom_is_jsarray(fmn_ref v) { return v->tag == FMN_TAG_VEC_REF; }
static void fmn_vdom_to_string_sb(fmn_sb *b, fmn_ref v) {
  switch (v->tag) {
  case FMN_TAG_STRING: fmn_sb_putn(b, FMN_STR(v)->data, FMN_STR(v)->len); break;
  case FMN_TAG_JBOOL: fmn_sb_puts(b, ((fmn_jbool *)v)->b ? "true" : "false"); break;
  case FMN_TAG_JINT: fmn_sb_int(b, ((fmn_jint *)v)->i); break;
  case FMN_TAG_JFLOAT: fmn_sb_float(b, ((fmn_jfloat *)v)->d); break;
  case FMN_TAG_JNULL: fmn_sb_puts(b, "null"); break;
  case FMN_TAG_VEC_REF: {               /* Array.prototype.join(","): null and undefined elements give "" */
    int64_t i, n = fmn_json_len(v);
    for (i = 0; i < n; i++) {
      fmn_ref e = fmn_json_at(v, i);
      if (i > 0) fmn_sb_puts(b, ",");
      if (e->tag != FMN_TAG_JNULL) fmn_vdom_to_string_sb(b, e);
    }
    break; }
  default: fmn_sb_puts(b, "[object Object]"); break;
  }
}
static fmn_ref fmn_vdom_to_string(fmn_ref v) {
  fmn_sb b;
  if (v->tag == FMN_TAG_STRING) { FMN_RC_DUP(v); return v; }
  fmn_sb_init(&b);
  fmn_vdom_to_string_sb(&b, v);
  return fmn_sb_str(&b);
}
static int fmn_vdom_js_space(uint32_t c) {        /* WhiteSpace and LineTerminator of ECMAScript */
  return c == 9 || c == 10 || c == 11 || c == 12 || c == 13 || c == 32 || c == 0xA0 || c == 0x1680 || (c >= 0x2000 && c <= 0x200A)
      || c == 0x2028 || c == 0x2029 || c == 0x202F || c == 0x205F || c == 0x3000 || c == 0xFEFF;
}
static uint32_t fmn_vdom_utf8(const unsigned char *s, int64_t n, int64_t *i) {   /* the code point at *i (valid UTF-8), *i moves on */
  uint32_t c = s[*i];
  int k = c < 0x80 ? 0 : c < 0xE0 ? 1 : c < 0xF0 ? 2 : 3, j;
  if (k > 0) c &= (uint32_t)(0x3F >> k);
  for (j = 1; j <= k && *i + j < n; j++) c = (c << 6) | (s[*i + j] & 0x3Fu);
  *i += k + 1;
  return c;
}
/* StringToNumber: trimmed; "" is 0; decimal literals, Infinity, 0x 0o 0b integers; anything else NaN */
static double fmn_vdom_string_to_number(fmn_ref s) {
  const unsigned char *p = (const unsigned char *)FMN_STR(s)->data;
  int64_t n = FMN_STR(s)->len, a = 0, z = n, i, j;
  char buf[512];
  for (;;) { int64_t k = a; if (a >= z) break; if (!fmn_vdom_js_space(fmn_vdom_utf8(p, z, &k))) break; a = k; }
  while (z > a) {                                   /* trailing: step back over one code point */
    int64_t k = z - 1;
    while (k > a && (p[k] & 0xC0u) == 0x80u) k--;
    { int64_t m = k; if (!fmn_vdom_js_space(fmn_vdom_utf8(p, z, &m))) break; }
    z = k;
  }
  if (a == z) return 0.0;
  if (z - a >= 2 && p[a] == '0' && ((p[a + 1] | 32) == 'x' || (p[a + 1] | 32) == 'o' || (p[a + 1] | 32) == 'b')) {
    int base = (p[a + 1] | 32) == 'x' ? 16 : (p[a + 1] | 32) == 'o' ? 8 : 2;
    double v = 0;
    if (z - a == 2) return NAN;
    for (i = a + 2; i < z; i++) {
      int c = p[i], d = c >= '0' && c <= '9' ? c - '0' : (c | 32) >= 'a' && (c | 32) <= 'f' ? (c | 32) - 'a' + 10 : 99;
      if (d >= base) return NAN;
      v = v * base + d;
    }
    return v;
  }
  i = a;
  if (p[i] == '+' || p[i] == '-') i++;
  if (z - i == 8 && memcmp(p + i, "Infinity", 8) == 0) return p[a] == '-' ? -INFINITY : INFINITY;
  {                                                  /* StrDecimalLiteral: digits [. digits] [e [+-] digits], at least one digit */
    int64_t d0 = i, digits = 0;
    while (i < z && p[i] >= '0' && p[i] <= '9') { i++; digits++; }
    if (i < z && p[i] == '.') { i++; while (i < z && p[i] >= '0' && p[i] <= '9') { i++; digits++; } }
    if (digits == 0) return NAN;
    if (i < z && (p[i] | 32) == 'e') {
      j = i + 1;
      if (j < z && (p[j] == '+' || p[j] == '-')) j++;
      if (j >= z || p[j] < '0' || p[j] > '9') return NAN;
      while (j < z && p[j] >= '0' && p[j] <= '9') j++;
      i = j;
    }
    (void)d0;
    if (i != z || z - a >= (int64_t)sizeof(buf)) return NAN;
    memcpy(buf, p + a, (size_t)(z - a));
    buf[z - a] = 0;
    return strtod(buf, NULL);
  }
}
static double fmn_vdom_to_number(fmn_ref v) {
  switch (v->tag) {
  case FMN_TAG_STRING: return fmn_vdom_string_to_number(v);
  case FMN_TAG_JBOOL: return ((fmn_jbool *)v)->b ? 1.0 : 0.0;
  case FMN_TAG_JINT: return (double)((fmn_jint *)v)->i;
  case FMN_TAG_JFLOAT: return ((fmn_jfloat *)v)->d;
  case FMN_TAG_JNULL: return 0.0;
  case FMN_TAG_VEC_REF: { fmn_ref s = fmn_vdom_to_string(v); double d = fmn_vdom_string_to_number(s); FMN_RC_DROP(s); return d; }
  default: return NAN;
  }
}
static int fmn_vdom_truthy(fmn_ref v) {
  switch (v->tag) {
  case FMN_TAG_STRING: return FMN_STR(v)->len > 0;
  case FMN_TAG_JBOOL: return ((fmn_jbool *)v)->b != 0;
  case FMN_TAG_JINT: return ((fmn_jint *)v)->i != 0;
  case FMN_TAG_JFLOAT: { double d = ((fmn_jfloat *)v)->d; return d == d && d != 0.0; }
  case FMN_TAG_JNULL: return 0;
  default: return 1;
  }
}
static int64_t fmn_vdom_to_int32(double d) {          /* WebIDL long: ToInt32 */
  double m;
  if (d != d || d == INFINITY || d == -INFINITY) return 0;
  d = d < 0 ? ceil(d) : floor(d);
  m = fmod(d, 4294967296.0);
  if (m < 0) m += 4294967296.0;
  return m >= 2147483648.0 ? (int64_t)(m - 4294967296.0) : (int64_t)m;
}

/* ---- the XSS checks of elm/virtual-dom 1.0.6 (VirtualDom.js: _VirtualDom_noScript .. _VirtualDom_noJavaScriptOrHtmlJson), as in
   an --optimize build (a refused URI becomes ""), whatever version the project lists (decision rev 294; DOM-DESIGN.md): 1.0.5
   lacks three of them, "svg:script" ((^|:)script), leading control characters ([\0-\x20\s]*) and the property __proto__ ---- */
static int fmn_vdom_re_space(const unsigned char *p, int64_t n, int64_t *i) {     /* \s of a JavaScript regex (no u flag) */
  int64_t k = *i;
  if (k >= n) return 0;
  if (!fmn_vdom_js_space(fmn_vdom_utf8(p, n, &k))) return 0;
  *i = k;
  return 1;
}
/* the letters of `word` in order, each followed by \s*, case insensitive (ASCII); a ':' or other non letter matches itself */
static int fmn_vdom_spaced(const unsigned char *p, int64_t n, int64_t *i, const char *word) {
  int64_t k = *i;
  for (; *word; word++) {
    if (k >= n || fmn_vdom_lower(p[k]) != fmn_vdom_lower((unsigned char)*word)) return 0;
    k++;
    if (word[1] != 0) while (fmn_vdom_re_space(p, n, &k)) {}
  }
  *i = k;
  return 1;
}
/* _VirtualDom_RE_js: leading \s, then the letters of "javascript:" each followed by \s (zero or more);
   _VirtualDom_RE_js_html also accepts "data:text/html" spelled the same way and followed by a comma or a semicolon */
static int fmn_vdom_re_js(fmn_ref s, int html) {
  const unsigned char *p = (const unsigned char *)FMN_STR(s)->data;
  int64_t n = FMN_STR(s)->len, i = 0, k;
  for (;;) { if (i < n && p[i] <= 0x20) { i++; continue; } if (!fmn_vdom_re_space(p, n, &i)) break; }     /* [\0-\x20\s]* */
  k = i;
  if (fmn_vdom_spaced(p, n, &k, "javascript:")) return 1;
  if (!html) return 0;
  k = i;
  if (!fmn_vdom_spaced(p, n, &k, "data")) return 0;
  while (fmn_vdom_re_space(p, n, &k)) {}
  if (!fmn_vdom_spaced(p, n, &k, ":")) return 0;
  while (fmn_vdom_re_space(p, n, &k)) {}
  if (!fmn_vdom_spaced(p, n, &k, "text")) return 0;
  while (fmn_vdom_re_space(p, n, &k)) {}
  if (!fmn_vdom_spaced(p, n, &k, "/")) return 0;
  while (fmn_vdom_re_space(p, n, &k)) {}
  if (!fmn_vdom_spaced(p, n, &k, "html")) return 0;
  while (fmn_vdom_re_space(p, n, &k)) {}
  return k < n && (p[k] == ',' || p[k] == ';');
}
static fmn_ref fmn_vdom_prefixed(const char *pre, fmn_ref s) {
  fmn_sb b;
  fmn_sb_init(&b);
  fmn_sb_puts(&b, pre);
  fmn_sb_putn(&b, FMN_STR(s)->data, FMN_STR(s)->len);
  return fmn_sb_str(&b);
}
static fmn_ref fmn_vdom_no_script(fmn_ref tag) {                      /* /(^|:)script$/i gives "p" */
  const char *t = FMN_STR(tag)->data;
  int64_t n = FMN_STR(tag)->len;
  if (n >= 6 && fmn_vdom_ieq(t + n - 6, 6, "script") && (n == 6 || t[n - 7] == ':')) return fmn_vdom_str("p");
  FMN_RC_DUP(tag);
  return tag;
}
static fmn_ref fmn_vdom_no_on_or_form_action(fmn_ref key) {           /* /^(on|formAction$)/i gives "data-" + key */
  const char *p = FMN_STR(key)->data;
  int64_t n = FMN_STR(key)->len;
  if ((n >= 2 && fmn_vdom_ieq(p, 2, "on")) || fmn_vdom_ieq(p, n, "formAction")) return fmn_vdom_prefixed("data-", key);
  FMN_RC_DUP(key);
  return key;
}
static fmn_ref fmn_vdom_no_inner_html_or_form_action(fmn_ref key) {
  if (fmn_vdom_streq(key, "innerHTML") || fmn_vdom_streq(key, "outerHTML") || fmn_vdom_streq(key, "formAction") || fmn_vdom_streq(key, "__proto__"))
    return fmn_vdom_prefixed("data-", key);
  FMN_RC_DUP(key);
  return key;
}
/* COMPAT-FIX1 (2): elm/virtual-dom 1.0.0 to 1.0.2 give `property`'s Json value to noJavaScriptOrHtmlUri, whose RE.test(value) reads
   String(value): a value that is not a string (true, 1, null, an object) is tested by its JavaScript text, as fmn_vdom_to_string
   writes it, and kept */
static int fmn_vdom_re_js_any(fmn_ref v, int html) {
  int bad;
  fmn_ref s;
  if (v->tag == FMN_TAG_STRING) return fmn_vdom_re_js(v, html);
  s = fmn_vdom_to_string(v);
  bad = fmn_vdom_re_js(s, html);
  FMN_RC_DROP(s);
  return bad;
}
static fmn_ref fmn_vdom_no_js_uri(fmn_ref v) { if (fmn_vdom_re_js_any(v, 0)) return fmn_vdom_str(""); FMN_RC_DUP(v); return v; }
static fmn_ref fmn_vdom_no_js_or_html_uri(fmn_ref v) { if (fmn_vdom_re_js_any(v, 1)) return fmn_vdom_str(""); FMN_RC_DUP(v); return v; }
static fmn_ref fmn_vdom_no_js_or_html_json(fmn_ref v) {
  int bad = 0;
  if (v->tag == FMN_TAG_STRING) bad = fmn_vdom_re_js(v, 1);
  else if (fmn_vdom_is_jsarray(v)) { fmn_ref s = fmn_vdom_to_string(v); bad = fmn_vdom_re_js(s, 1); FMN_RC_DROP(s); }
  if (bad) return fmn_vdom_str("");
  FMN_RC_DUP(v);
  return v;
}

/* ---- facts ---- */
static fmn_ref fmn_vdom_fact_new(int kind, fmn_ref key, fmn_ref value) {       /* both borrowed */
  fmn_vdom_fact *f = (fmn_vdom_fact *)fmn_alloc(sizeof(fmn_vdom_fact), FMN_TAG_VD_FACT, 2);
  FMN_RC_DUP(key); FMN_RC_DUP(value);
  f->key = key; f->value = value; f->tagger = NULL; f->kind = (uint8_t)kind; f->cin = f->cout = 'p';
  return &f->h;
}
static fmn_ref fmn_vdom_style(fmn_ref key, fmn_ref value) { return fmn_vdom_fact_new(FMN_VD_STYLE, key, value); }
static fmn_ref fmn_vdom_property(fmn_ref key, fmn_ref value) { return fmn_vdom_fact_new(FMN_VD_PROP, key, value); }
static fmn_ref fmn_vdom_attribute(fmn_ref key, fmn_ref value) { return fmn_vdom_fact_new(FMN_VD_ATTR, key, value); }
static fmn_ref fmn_vdom_attribute_ns(fmn_ref ns, fmn_ref key, fmn_ref value) {
  fmn_vdom_nsval *p = (fmn_vdom_nsval *)fmn_alloc(sizeof(fmn_vdom_nsval), FMN_TAG_VD_NSVAL, 2);
  fmn_ref f;
  FMN_RC_DUP(ns); FMN_RC_DUP(value);
  p->ns = ns; p->value = value;
  f = fmn_vdom_fact_new(FMN_VD_ATTR_NS, key, &p->h);
  FMN_RC_DROP(&p->h);
  return f;
}
/* VirtualDom.on: the handler is stored (a static view runs no events) */
static fmn_ref fmn_vdom_on(fmn_ref key, fmn_ref handler) { return fmn_vdom_fact_new(FMN_VD_EVENT, key, handler); }
/* DOM-c: the overlay's VirtualDom.on (FmnOverlayBrowser.onEvent): the EVENT fact's value is an EVH; all borrowed */
static fmn_ref fmn_vdom_on_ev(char cmsg, fmn_ref key, fmn_ref handler, fmn_ref first, fmn_ref second, fmn_ref message, fmn_ref stop, fmn_ref prevent) {
  fmn_vdom_evh *e = (fmn_vdom_evh *)fmn_alloc(sizeof(fmn_vdom_evh), FMN_TAG_VD_EVH, 6);
  fmn_ref f;
  FMN_RC_DUP(handler); FMN_RC_DUP(first); FMN_RC_DUP(second); FMN_RC_DUP(message); FMN_RC_DUP(stop); FMN_RC_DUP(prevent);
  e->handler = handler; e->first = first; e->second = second; e->message = message; e->stop = stop; e->prevent = prevent; e->cmsg = cmsg;
  f = fmn_vdom_fact_new(FMN_VD_EVENT, key, &e->h);
  FMN_RC_DROP(&e->h);
  return f;
}
/* VirtualDom.mapAttribute: an event gets the function (applied to the message when the event runs, DOM-c); any other fact is itself.
   A second mapping of an event composes: the new fact holds the function and, as its value, the mapped fact. */
static fmn_ref fmn_vdom_map_attribute(char cin, char cout, fmn_ref func, fmn_ref attr) {
  fmn_vdom_fact *a = FMN_VD_FACT(attr), *f;
  if (a->kind != FMN_VD_EVENT) { FMN_RC_DUP(attr); return attr; }
  f = (fmn_vdom_fact *)fmn_alloc(sizeof(fmn_vdom_fact), FMN_TAG_VD_FACT, 3);
  FMN_RC_DUP(a->key); FMN_RC_DUP(attr); FMN_RC_DUP(func);
  f->key = a->key; f->value = attr; f->tagger = func; f->kind = FMN_VD_EVENT; f->cin = cin; f->cout = cout;
  return &f->h;
}

/* an ordered map under construction (JS object order: index keys ascending first, then insertion order) */
typedef struct fmn_vdom_om { fmn_ref *k; fmn_ref *v; int64_t n, cap; } fmn_vdom_om;
static void fmn_vdom_om_put(fmn_vdom_om *m, fmn_ref key, fmn_ref val) {          /* key borrowed, val consumed */
  int64_t i, at, ix = fmn_json_index_key(key);
  for (i = 0; i < m->n; i++)
    if (FMN_STR(m->k[i])->len == FMN_STR(key)->len && memcmp(FMN_STR(m->k[i])->data, FMN_STR(key)->data, (size_t)FMN_STR(key)->len) == 0) {
      FMN_RC_DROP(m->v[i]); m->v[i] = val; return;
    }
  if (m->n == m->cap) {
    m->cap = m->cap == 0 ? 8 : m->cap * 2;
    m->k = (fmn_ref *)realloc(m->k, (size_t)m->cap * sizeof(fmn_ref));
    m->v = (fmn_ref *)realloc(m->v, (size_t)m->cap * sizeof(fmn_ref));
    if (m->k == NULL || m->v == NULL) fmn_oom();
  }
  at = m->n;
  if (ix >= 0) { at = 0; while (at < m->n && fmn_json_index_key(m->k[at]) >= 0 && fmn_json_index_key(m->k[at]) < ix) at++; }
  for (i = m->n; i > at; i--) { m->k[i] = m->k[i - 1]; m->v[i] = m->v[i - 1]; }
  FMN_RC_DUP(key);
  m->k[at] = key; m->v[at] = val; m->n++;
}
static fmn_ref fmn_vdom_om_get(const fmn_vdom_om *m, fmn_ref key) {
  int64_t i;
  for (i = 0; i < m->n; i++)
    if (FMN_STR(m->k[i])->len == FMN_STR(key)->len && memcmp(FMN_STR(m->k[i])->data, FMN_STR(key)->data, (size_t)FMN_STR(key)->len) == 0) return m->v[i];
  return NULL;
}
static void fmn_vdom_om_arrays(fmn_vdom_om *m, fmn_ref *keys, fmn_ref *vals) {   /* moves the entries into two JsArrays */
  int64_t i;
  *keys = fmn_ja_new(m->n, FMN_TAG_VEC_REF);
  *vals = fmn_ja_new(m->n, FMN_TAG_VEC_REF);
  for (i = 0; i < m->n; i++) { fmn_ja_data(*keys)[i].p = m->k[i]; fmn_ja_data(*vals)[i].p = m->v[i]; }
  free(m->k); free(m->v);
}
/* _VirtualDom_addClass: classes ? classes + ' ' + newClass : newClass (JS truthiness and string conversion); newClass borrowed */
static void fmn_vdom_add_class(fmn_vdom_om *m, fmn_ref key, fmn_ref newClass) {
  fmn_ref old = fmn_vdom_om_get(m, key);
  if (old != NULL && fmn_vdom_truthy(old)) {
    fmn_sb b;
    fmn_sb_init(&b);
    fmn_vdom_to_string_sb(&b, old);
    fmn_sb_puts(&b, " ");
    fmn_vdom_to_string_sb(&b, newClass);
    fmn_vdom_om_put(m, key, fmn_sb_str(&b));
  } else {
    FMN_RC_DUP(newClass);
    fmn_vdom_om_put(m, key, newClass);
  }
}
/* _VirtualDom_organizeFacts: the list is borrowed */
static fmn_ref fmn_vdom_organize(fmn_ref list) {
  fmn_vdom_om top = { NULL, NULL, 0, 0 }, cat[5] = { { NULL, NULL, 0, 0 }, { NULL, NULL, 0, 0 }, { NULL, NULL, 0, 0 }, { NULL, NULL, 0, 0 }, { NULL, NULL, 0, 0 } };
  int used[5] = { 0, 0, 0, 0, 0 };
  int64_t i;
  fmn_vdom_facts *r;
  for (; list->tag != 0u; list = ((fmn_vdom_cell2 *)list)->f1) {
    fmn_vdom_fact *f = FMN_VD_FACT(((fmn_vdom_cell2 *)list)->f0);
    if (f->kind == FMN_VD_PROP) {
      if (fmn_vdom_streq(f->key, "className")) fmn_vdom_add_class(&top, f->key, f->value);
      else { FMN_RC_DUP(f->value); fmn_vdom_om_put(&top, f->key, f->value); }
      continue;
    }
    if (!used[f->kind]) {                     /* the category's place in the object: where it first appears (a placeholder) */
      fmn_ref k = fmn_vdom_sstr_ref(1 + f->kind);
      used[f->kind] = 1;
      fmn_vdom_om_put(&top, k, fmn_vdom_sstr_ref(0));
      FMN_RC_DROP(k);
    }
    if (f->kind == FMN_VD_ATTR && fmn_vdom_streq(f->key, "class")) fmn_vdom_add_class(&cat[f->kind], f->key, f->value);
    else {
      fmn_ref v = f->kind == FMN_VD_EVENT ? &f->h : f->value;
      FMN_RC_DUP(v);
      fmn_vdom_om_put(&cat[f->kind], f->key, v);
    }
  }
  for (i = 0; i < top.n; i++) {
    int k;
    for (k = 0; k < 5; k++)
      if (used[k] && top.k[i] == &fmn_vdom_strs[1 + k].h) {
        fmn_vdom_map_o *mp = (fmn_vdom_map_o *)fmn_alloc(sizeof(fmn_vdom_map_o), FMN_TAG_VD_MAP, 2);
        fmn_vdom_om_arrays(&cat[k], &mp->keys, &mp->vals);
        mp->kind = (uint8_t)k;
        FMN_RC_DROP(top.v[i]);
        top.v[i] = &mp->h;
      }
  }
  r = (fmn_vdom_facts *)fmn_alloc(sizeof(fmn_vdom_facts), FMN_TAG_VD_FACTS, 2);
  fmn_vdom_om_arrays(&top, &r->keys, &r->vals);
  return &r->h;
}

/* ---- nodes ---- */
static int64_t fmn_vdom_desc_of(fmn_ref n) {
  return n->tag == FMN_TAG_VD_NODE || n->tag == FMN_TAG_VD_KEYED ? FMN_VD_NODE(n)->desc : n->tag == FMN_TAG_VD_TAGGER ? ((fmn_vdom_tagger *)n)->desc : 0;
}
static fmn_ref fmn_vdom_text(fmn_ref s) {
  fmn_vdom_text_o *t = (fmn_vdom_text_o *)fmn_alloc(sizeof(fmn_vdom_text_o), FMN_TAG_VD_TEXT, 1);
  FMN_RC_DUP(s);
  t->text = s;
  return &t->h;
}
static fmn_ref fmn_vdom_node_any(fmn_ref ns, fmn_ref tag, fmn_ref facts, fmn_ref kids, int keyed) {
  int64_t n = fmn_vdom_list_len(kids), i = 0, desc = 0;
  fmn_vdom_node_o *o = (fmn_vdom_node_o *)fmn_alloc(sizeof(fmn_vdom_node_o), keyed ? FMN_TAG_VD_KEYED : FMN_TAG_VD_NODE, keyed ? 5 : 4);
  fmn_ref l;
  FMN_RC_DUP(tag); FMN_RC_DUP(ns);
  o->tag = tag; o->ns = ns; o->facts = fmn_vdom_organize(facts);
  o->kids = fmn_ja_new(n, FMN_TAG_VEC_REF);
  o->keys = keyed ? fmn_ja_new(n, FMN_TAG_VEC_REF) : NULL;
  for (l = kids; l->tag != 0u; i++) {
    fmn_ref kid;
    kid = ((fmn_vdom_cell2 *)l)->f0;
    l = ((fmn_vdom_cell2 *)l)->f1;
    if (keyed) {
      fmn_vdom_cell2 *box = (fmn_vdom_cell2 *)kid;
      FMN_RC_DUP(box->f0);
      fmn_ja_data(o->keys)[i].p = box->f0;
      kid = box->f1;
    }
    FMN_RC_DUP(kid);
    fmn_ja_data(o->kids)[i].p = kid;
    desc += fmn_vdom_desc_of(kid);
  }
  o->desc = desc + n;
  return &o->h;
}
static fmn_ref fmn_vdom_node(fmn_ref tag, fmn_ref facts, fmn_ref kids) { return fmn_vdom_node_any(&fmn_vdom_strs[0].h, tag, facts, kids, 0); }
static fmn_ref fmn_vdom_node_ns(fmn_ref ns, fmn_ref tag, fmn_ref facts, fmn_ref kids) { return fmn_vdom_node_any(ns, tag, facts, kids, 0); }
static fmn_ref fmn_vdom_keyed(fmn_ref tag, fmn_ref facts, fmn_ref kids) { return fmn_vdom_node_any(&fmn_vdom_strs[0].h, tag, facts, kids, 1); }
static fmn_ref fmn_vdom_keyed_ns(fmn_ref ns, fmn_ref tag, fmn_ref facts, fmn_ref kids) { return fmn_vdom_node_any(ns, tag, facts, kids, 1); }
static fmn_ref fmn_vdom_map(char cin, char cout, fmn_ref tagger, fmn_ref node) {
  fmn_vdom_tagger *t = (fmn_vdom_tagger *)fmn_alloc(sizeof(fmn_vdom_tagger), FMN_TAG_VD_TAGGER, 2);
  FMN_RC_DUP(tagger); FMN_RC_DUP(node);
  t->tagger = tagger; t->node = node; t->desc = 1 + fmn_vdom_desc_of(node); t->cin = cin; t->cout = cout;
  return &t->h;
}
/* Html.Lazy: func borrowed, the n arguments consumed (codes[i] == 'p': a reference, stored among the packed references) */
static fmn_ref fmn_vdom_lazy_s(fmn_ref func, int n, const char *codes, const fmn_word *args, const char *const *shapes);
static fmn_ref fmn_vdom_lazy(fmn_ref func, int n, const char *codes, const fmn_word *args) { return fmn_vdom_lazy_s(func, n, codes, args, NULL); }
/* DOM-b: code 's' is a record (a box), a reference kept with its shape in words[i] (the diff compares it field by field, fmn_vdb_box_same) */
static fmn_ref fmn_vdom_lazy_s(fmn_ref func, int n, const char *codes, const fmn_word *args, const char *const *shapes) {
  fmn_vdom_thunk *t = (fmn_vdom_thunk *)fmn_alloc(sizeof(fmn_vdom_thunk), FMN_TAG_VD_THUNK, 2);
  int i, r = 0;
  FMN_RC_DUP(func);
  t->node = (fmn_ref)&fmn_nul0; t->func = func; t->nargs = (uint32_t)n;
  memset(t->codes, 0, sizeof(t->codes));
  for (i = 0; i < n; i++) {
    t->codes[i] = codes[i];
    t->words[i].i = 0;
    if (codes[i] == 'p' || codes[i] == 's') { t->refs[r++] = args[i].p; if (codes[i] == 's') t->words[i].i = (int64_t)(intptr_t)shapes[i]; } else t->words[i] = args[i];
  }
  t->h.nptr = (uint8_t)(2 + r);
  return &t->h;
}
/* the node of a thunk: computed once (Elm keeps it in the thunk) */
static fmn_ref fmn_vdom_force(fmn_ref th) {
  fmn_vdom_thunk *t = FMN_VD_THUNK(th);
  fmn_word a[FMN_VD_LAZY_MAX];
  unsigned mask = 0;
  int i, r = 0;
  fmn_word res;
  if (t->node != (fmn_ref)&fmn_nul0) return t->node;
  for (i = 0; i < (int)t->nargs; i++) {
    if (t->codes[i] == 'p' || t->codes[i] == 's') { a[i].i = 0; a[i].p = t->refs[r++]; FMN_RC_DUP(a[i].p); mask |= 1u << i; }
    else a[i] = t->words[i];
  }
  switch (t->nargs) {
  case 1: res = fmn_ap1(t->func, mask, a[0]); break;
  case 2: res = fmn_ap2(t->func, mask, a[0], a[1]); break;
  case 3: res = fmn_ap3(t->func, mask, a[0], a[1], a[2]); break;
  case 4: res = fmn_ap4(t->func, mask, a[0], a[1], a[2], a[3]); break;
  case 5: res = fmn_ap5(t->func, mask, a[0], a[1], a[2], a[3], a[4]); break;
  case 6: res = fmn_ap6(t->func, mask, a[0], a[1], a[2], a[3], a[4], a[5]); break;
  case 7: res = fmn_ap7(t->func, mask, a[0], a[1], a[2], a[3], a[4], a[5], a[6]); break;
  default: res = fmn_ap8(t->func, mask, a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7]); break;
  }
  t->node = res.p;
  return t->node;
}

/* ---- toHtml: the DOM of _VirtualDom_render, then the HTML fragment serialization (innerHTML of its parent) ----
   The element is simulated as an ordered attribute list; properties change attributes through the reflection table below. It prints
   static views only (main : Html msg). Rendered are the properties that have an HTML form (rev 383): those of the table (className as
   class, id, htmlFor as for, disabled and the other booleans: present when true), textContent as the element's text (escaped, before the
   children), and, unlike a browser's serializer, the live state of form controls: value of an input as the value attribute and of a
   textarea as its content, checked and selected as attributes. Documented limit: every other property (a select's value,
   indeterminate, a custom element's own properties) is not rendered. */
#define FMN_VD_NS_HTML  "http://www.w3.org/1999/xhtml"
#define FMN_VD_NS_SVG   "http://www.w3.org/2000/svg"
#define FMN_VD_NS_XML   "http://www.w3.org/XML/1998/namespace"
#define FMN_VD_NS_XMLNS "http://www.w3.org/2000/xmlns/"
#define FMN_VD_NS_XLINK "http://www.w3.org/1999/xlink"

typedef struct fmn_vdom_attr { fmn_ref ns; char *qname; char *local; fmn_sb value; } fmn_vdom_attr;   /* ns NULL: no namespace */
typedef struct fmn_vdom_el {
  int html;                       /* an element of the HTML namespace (createElement, or nodeNS with the XHTML namespace) */
  int svg;
  char *local;                    /* the name it serializes as: lowercase for createElement, the qualified name for createElementNS */
  fmn_vdom_attr *a; int64_t n, cap;
  int styleSet;                   /* a declaration was set: the style attribute exists */
  fmn_vdom_om style;                /* declarations: CSS name -> value (insertion order) */
  int64_t styleAt;                /* index of the style attribute in a */
  int dirty; fmn_sb ivalue;       /* an input's value set in the value mode (the dirty value), see fmn_vdom_type_changed */
  fmn_ref text, area;             /* the textContent property; a textarea's value property (owned, or NULL) */
} fmn_vdom_el;

static char *fmn_vdom_cdup(const char *p, int64_t n) { char *s = (char *)malloc((size_t)n + 1); if (s == NULL) fmn_oom(); memcpy(s, p, (size_t)n); s[n] = 0; return s; }
static fmn_vdom_attr *fmn_vdom_attr_find(fmn_vdom_el *e, const char *qname) {
  int64_t i;
  for (i = 0; i < e->n; i++) if (strcmp(e->a[i].qname, qname) == 0) return &e->a[i];
  return NULL;
}
static fmn_vdom_attr *fmn_vdom_attr_add(fmn_vdom_el *e, fmn_ref ns, const char *qname, const char *local) {
  fmn_vdom_attr *a;
  if (e->n == e->cap) { e->cap = e->cap == 0 ? 8 : e->cap * 2; e->a = (fmn_vdom_attr *)realloc(e->a, (size_t)e->cap * sizeof(fmn_vdom_attr)); if (e->a == NULL) fmn_oom(); }
  a = &e->a[e->n++];
  a->ns = ns; a->qname = fmn_vdom_cdup(qname, (int64_t)strlen(qname)); a->local = fmn_vdom_cdup(local, (int64_t)strlen(local));
  fmn_sb_init(&a->value);
  return a;
}
static void fmn_vdom_attr_remove(fmn_vdom_el *e, const char *qname) {
  int64_t i;
  for (i = 0; i < e->n; i++)
    if (strcmp(e->a[i].qname, qname) == 0 && e->a[i].ns == NULL) {
      free(e->a[i].qname); free(e->a[i].local); free(e->a[i].value.p);
      if (e->styleAt > i) e->styleAt--;
      memmove(&e->a[i], &e->a[i + 1], (size_t)(e->n - i - 1) * sizeof(fmn_vdom_attr));
      e->n--;
      return;
    }
}
/* setAttribute(name, value): an HTML element lowercases the name (ASCII) */
static int fmn_vdom_input_value_attr(fmn_vdom_el *e, int *on);
static void fmn_vdom_type_changed(fmn_vdom_el *e, int wasDefault);
static void fmn_vdom_set_attr(fmn_vdom_el *e, const char *name, int64_t nlen, const char *val, int64_t vlen) {
  char *q = fmn_vdom_cdup(name, nlen);
  fmn_vdom_attr *a;
  int64_t i;
  int on, wasDefault = 0, isType;
  if (e->html) for (i = 0; i < nlen; i++) q[i] = (char)fmn_vdom_lower((unsigned char)q[i]);
  isType = e->html && strcmp(e->local, "input") == 0 && strcmp(q, "type") == 0;
  if (isType) wasDefault = fmn_vdom_input_value_attr(e, &on);
  a = fmn_vdom_attr_find(e, q);
  if (a == NULL) a = fmn_vdom_attr_add(e, NULL, q, q); else a->value.n = 0;
  fmn_sb_putn(&a->value, val, vlen);
  free(q);
  if (isType) fmn_vdom_type_changed(e, wasDefault);
}
static void fmn_vdom_set_attr_c(fmn_vdom_el *e, const char *name, const char *val) { fmn_vdom_set_attr(e, name, (int64_t)strlen(name), val, (int64_t)strlen(val)); }
/* setAttributeNS(ns, qualifiedName, value): an attribute with the same namespace and local name keeps its place */
static void fmn_vdom_set_attr_ns(fmn_vdom_el *e, fmn_ref ns, fmn_ref qname, fmn_ref val) {
  const char *q = FMN_STR(qname)->data, *colon = strchr(q, ':');
  const char *local = colon ? colon + 1 : q;
  fmn_ref nsr = FMN_STR(ns)->len == 0 ? NULL : ns;
  fmn_vdom_attr *a = NULL;
  int64_t i;
  for (i = 0; i < e->n; i++) {
    fmn_vdom_attr *b = &e->a[i];
    if (strcmp(b->local, local) == 0 && ((b->ns == NULL && nsr == NULL) || (b->ns != NULL && nsr != NULL && FMN_STR(b->ns)->len == FMN_STR(nsr)->len
          && memcmp(FMN_STR(b->ns)->data, FMN_STR(nsr)->data, (size_t)FMN_STR(nsr)->len) == 0))) { a = b; break; }
  }
  if (a == NULL) a = fmn_vdom_attr_add(e, nsr, q, local); else a->value.n = 0;
  fmn_sb_putn(&a->value, FMN_STR(val)->data, FMN_STR(val)->len);
}

/* the CSS name of a key of domNode.style: a key with '-' as it is; camelCase to dashes (webkitX to -webkit-x, cssFloat to float) */
static void fmn_vdom_css_name(fmn_sb *b, fmn_ref key) {
  const char *p = FMN_STR(key)->data;
  int64_t n = FMN_STR(key)->len, i;
  if (memchr(p, '-', (size_t)n) != NULL) { fmn_sb_putn(b, p, n); return; }
  if (fmn_vdom_streq(key, "cssFloat")) { fmn_sb_puts(b, "float"); return; }
  if (n > 6 && memcmp(p, "webkit", 6) == 0 && p[6] >= 'A' && p[6] <= 'Z') fmn_sb_puts(b, "-");
  for (i = 0; i < n; i++) {
    if (p[i] >= 'A' && p[i] <= 'Z') { char c[2] = { '-', (char)(p[i] + 32) }; fmn_sb_putn(b, c, 2); }
    else fmn_sb_putn(b, p + i, 1);
  }
}
/* domNode.style[key] = value: values are kept as written (a browser also drops invalid values and normalizes: see DOM-DESIGN.md) */
static void fmn_vdom_set_style(fmn_vdom_el *e, fmn_ref key, fmn_ref value) {
  fmn_sb b;
  fmn_ref name;
  int64_t i;
  /* Elm sets node.style[key], which does nothing for a custom property ("--name"): no declaration, no style attribute (rev 382) */
  if (FMN_STR(key)->len >= 2 && FMN_STR(key)->data[0] == '-' && FMN_STR(key)->data[1] == '-') return;
  fmn_sb_init(&b);
  fmn_vdom_css_name(&b, key);
  name = fmn_sb_str(&b);
  if (FMN_STR(value)->len == 0) {
    for (i = 0; i < e->style.n; i++)
      if (FMN_STR(e->style.k[i])->len == FMN_STR(name)->len && memcmp(FMN_STR(e->style.k[i])->data, FMN_STR(name)->data, (size_t)FMN_STR(name)->len) == 0) {
        FMN_RC_DROP(e->style.k[i]); FMN_RC_DROP(e->style.v[i]);
        memmove(&e->style.k[i], &e->style.k[i + 1], (size_t)(e->style.n - i - 1) * sizeof(fmn_ref));
        memmove(&e->style.v[i], &e->style.v[i + 1], (size_t)(e->style.n - i - 1) * sizeof(fmn_ref));
        e->style.n--;
        break;
      }
    if (!e->styleSet) { FMN_RC_DROP(name); return; }
  } else {
    FMN_RC_DUP(value);
    fmn_vdom_om_put(&e->style, name, value);
  }
  FMN_RC_DROP(name);
  if (!e->styleSet) { fmn_vdom_attr *a = fmn_vdom_attr_find(e, "style"); e->styleSet = 1; if (a == NULL) a = fmn_vdom_attr_add(e, NULL, "style", "style"); e->styleAt = a - e->a; }
  {
    fmn_vdom_attr *a = &e->a[e->styleAt];
    a->value.n = 0;
    for (i = 0; i < e->style.n; i++) {
      if (i > 0) fmn_sb_puts(&a->value, " ");
      fmn_sb_putn(&a->value, FMN_STR(e->style.k[i])->data, FMN_STR(e->style.k[i])->len);
      fmn_sb_puts(&a->value, ": ");
      fmn_sb_putn(&a->value, FMN_STR(e->style.v[i])->data, FMN_STR(e->style.v[i])->len);
      fmn_sb_puts(&a->value, ";");
    }
  }
}

/* the reflection of properties of HTML elements as content attributes (the HTML standard's IDL; see DOM-DESIGN.md).
   kind: S string, B boolean, L long, U unsigned long, D double, T "true"/"false", Y "yes"/"no", H hidden, C contentEditable,
   V the value of an input (only in the value modes "default" and "default/on"). tags: " a b " or "*" for every HTML element. */
typedef struct fmn_vdom_refl { const char *prop; const char *attr; char kind; const char *tags; } fmn_vdom_refl;
static const fmn_vdom_refl fmn_vdom_refls[] = {
  { "title", "title", 'S', "*" }, { "lang", "lang", 'S', "*" }, { "dir", "dir", 'S', "*" }, { "accessKey", "accesskey", 'S', "*" },
  { "hidden", "hidden", 'H', "*" }, { "tabIndex", "tabindex", 'L', "*" }, { "draggable", "draggable", 'T', "*" },
  { "spellcheck", "spellcheck", 'T', "*" }, { "translate", "translate", 'Y', "*" }, { "autofocus", "autofocus", 'B', "*" },
  { "contentEditable", "contenteditable", 'C', "*" }, { "inputMode", "inputmode", 'S', "*" }, { "enterKeyHint", "enterkeyhint", 'S', "*" },
  { "autocapitalize", "autocapitalize", 'S', "*" },
  { "alt", "alt", 'S', " img input area " },
  { "src", "src", 'S', " img input video audio track iframe embed script source frame " },
  { "srcdoc", "srcdoc", 'S', " iframe " }, { "sandbox", "sandbox", 'S', " iframe " },
  { "autoplay", "autoplay", 'B', " video audio " }, { "controls", "controls", 'B', " video audio " }, { "loop", "loop", 'B', " video audio " },
  { "preload", "preload", 'S', " video audio " }, { "poster", "poster", 'S', " video " },
  { "default", "default", 'B', " track " }, { "kind", "kind", 'S', " track " }, { "label", "label", 'S', " track option optgroup " },
  { "srclang", "srclang", 'S', " track " },
  { "type", "type", 'S', " input button a link ol li object embed source script style " },
  { "checked", "checked", 'B', " input " }, { "selected", "selected", 'B', " option " },
  { "value", "value", 'V', " input " }, { "value", "value", 'S', " option button data param " }, { "value", "value", 'L', " li " },
  { "value", "value", 'D', " meter progress " },
  { "defaultValue", "value", 'S', " input " }, { "defaultChecked", "checked", 'B', " input " }, { "defaultSelected", "selected", 'B', " option " },
  { "placeholder", "placeholder", 'S', " input textarea " }, { "accept", "accept", 'S', " input " },
  { "acceptCharset", "accept-charset", 'S', " form " }, { "action", "action", 'S', " form " },
  { "autocomplete", "autocomplete", 'S', " input textarea select form " }, { "enctype", "enctype", 'S', " form " },
  { "method", "method", 'S', " form " }, { "noValidate", "novalidate", 'B', " form " },
  { "target", "target", 'S', " a area form base " },
  { "name", "name", 'S', " input button textarea select form iframe img map a object output param meta fieldset slot embed " },
  { "disabled", "disabled", 'B', " input button textarea select option optgroup fieldset " },
  { "multiple", "multiple", 'B', " input select " }, { "pattern", "pattern", 'S', " input " },
  { "readOnly", "readonly", 'B', " input textarea " }, { "required", "required", 'B', " input textarea select " },
  { "htmlFor", "for", 'S', " label output " },
  { "max", "max", 'S', " input " }, { "min", "min", 'S', " input " }, { "step", "step", 'S', " input " },
  { "max", "max", 'D', " meter progress " }, { "min", "min", 'D', " meter " },
  { "wrap", "wrap", 'S', " textarea " }, { "isMap", "ismap", 'B', " img " }, { "useMap", "usemap", 'S', " img input object " },
  { "shape", "shape", 'S', " area a " }, { "coords", "coords", 'S', " area a " },
  { "align", "align", 'S', " div img input td th iframe p h1 h2 h3 h4 h5 h6 table tr thead tbody tfoot caption col colgroup legend hr embed object " },
  { "cite", "cite", 'S', " blockquote q del ins " },
  { "href", "href", 'S', " a area link base " }, { "download", "download", 'S', " a area " }, { "hreflang", "hreflang", 'S', " a link " },
  { "ping", "ping", 'S', " a area " }, { "rel", "rel", 'S', " a area link form " },
  { "reversed", "reversed", 'B', " ol " }, { "start", "start", 'L', " ol " },
  { "headers", "headers", 'S', " td th " }, { "scope", "scope", 'S', " td th " }, { "abbr", "abbr", 'S', " td th " },
  { "span", "span", 'U', " col colgroup " }, { "colSpan", "colspan", 'U', " td th " }, { "rowSpan", "rowspan", 'U', " td th " },
  { "cols", "cols", 'U', " textarea " }, { "rows", "rows", 'U', " textarea " }, { "size", "size", 'U', " input select " },
  { "maxLength", "maxlength", 'L', " input textarea " }, { "minLength", "minlength", 'L', " input textarea " },
  { "width", "width", 'U', " img input video canvas " }, { "height", "height", 'U', " img input video canvas " },
  { NULL, NULL, 0, NULL } };

static int fmn_vdom_tag_in(const char *local, const char *tags) {
  const char *p;
  size_t n = strlen(local);
  if (tags[0] == '*') return 1;
  for (p = strstr(tags, local); p != NULL; p = strstr(p + 1, local))
    if (p[-1] == ' ' && p[n] == ' ') return 1;
  return 0;
}
/* the string a text property of the DOM (textContent, the value of a form control) gets from a value: null is "" */
static fmn_ref fmn_vdom_text_value(fmn_ref v) { return v->tag == FMN_TAG_JNULL ? fmn_str_new("", 0) : fmn_vdom_to_string(v); }
static void fmn_vdom_set_attr_s(fmn_vdom_el *e, const char *attr, fmn_ref s) { fmn_vdom_set_attr(e, attr, (int64_t)strlen(attr), FMN_STR(s)->data, FMN_STR(s)->len); }
static void fmn_vdom_set_attr_num(fmn_vdom_el *e, const char *attr, double d, int integer) {
  fmn_sb b;
  fmn_ref s;
  fmn_sb_init(&b);
  if (integer) fmn_sb_int(&b, (int64_t)d); else fmn_sb_float(&b, d);
  s = fmn_sb_str(&b);
  fmn_vdom_set_attr_s(e, attr, s);
  FMN_RC_DROP(s);
}
/* the input's value mode is "default" or "default/on" (then .value is the value attribute) */
static int fmn_vdom_input_value_attr(fmn_vdom_el *e, int *on) {
  fmn_vdom_attr *t = fmn_vdom_attr_find(e, "type");
  static const char *modes[] = { "hidden", "submit", "image", "reset", "button", "checkbox", "radio", NULL };
  int i;
  *on = 0;
  if (t == NULL) return 0;
  for (i = 0; modes[i] != NULL; i++)
    if (fmn_vdom_ieq(t->value.p, t->value.n, modes[i])) { *on = i >= 5; return 1; }
  return 0;
}
/* the type of an input changed (HTML, the type attribute): from the value mode to a default mode, a non-empty value goes into the
   value attribute; from a default mode to the value mode, the value is the attribute's again (not dirty) */
static void fmn_vdom_type_changed(fmn_vdom_el *e, int wasDefault) {
  int on, isDefault = fmn_vdom_input_value_attr(e, &on);
  if (!wasDefault && isDefault && e->dirty && e->ivalue.n > 0) fmn_vdom_set_attr(e, "value", 5, e->ivalue.p, e->ivalue.n);
  if (wasDefault != isDefault) e->dirty = 0;
}
/* domNode[key] = value, with Elm's guard for value and checked: ((key !== 'value' && key !== 'checked') || domNode[key] !== value) */
static void fmn_vdom_set_prop(fmn_vdom_el *e, fmn_ref key, fmn_ref v) {
  const fmn_vdom_refl *r;
  if (fmn_vdom_streq(key, "id")) { fmn_ref s = fmn_vdom_to_string(v); fmn_vdom_set_attr_s(e, "id", s); FMN_RC_DROP(s); return; }
  if (fmn_vdom_streq(key, "className")) {
    if (!e->svg) { fmn_ref s = fmn_vdom_to_string(v); fmn_vdom_set_attr_s(e, "class", s); FMN_RC_DROP(s); }   /* SVG: read-only (a TypeError in Elm's strict code) */
    return;
  }
  if (e->svg && fmn_vdom_streq(key, "tabIndex")) { fmn_vdom_set_attr_num(e, "tabindex", (double)fmn_vdom_to_int32(fmn_vdom_to_number(v)), 1); return; }
  if (fmn_vdom_streq(key, "textContent")) {
    if (e->text != NULL) FMN_RC_DROP(e->text);
    e->text = fmn_vdom_text_value(v);
    return;
  }
  if (!e->html) return;
  if (fmn_vdom_streq(key, "value") && strcmp(e->local, "textarea") == 0) {      /* the guard: "" leaves an empty untouched textarea */
    fmn_ref s = fmn_vdom_text_value(v);
    if (FMN_STR(s)->len == 0 && e->area == NULL && (e->text == NULL || FMN_STR(e->text)->len == 0)) { FMN_RC_DROP(s); return; }
    if (e->area != NULL) FMN_RC_DROP(e->area);
    e->area = s;
    return;
  }
  for (r = fmn_vdom_refls; r->prop != NULL; r++) {
    if (!fmn_vdom_streq(key, r->prop) || !fmn_vdom_tag_in(e->local, r->tags)) continue;
    switch (r->kind) {
    case 'V': {
      int on;
      if (!fmn_vdom_input_value_attr(e, &on)) {          /* the value mode: no attribute, the value is dirty */
        fmn_ref s = fmn_vdom_text_value(v);
        fmn_vdom_attr *d = fmn_vdom_attr_find(e, "value");
        if (!(FMN_STR(s)->len == 0 && !e->dirty && (d == NULL || d->value.n == 0))) {
          if (e->ivalue.p == NULL) fmn_sb_init(&e->ivalue);
          e->ivalue.n = 0;
          fmn_sb_putn(&e->ivalue, FMN_STR(s)->data, FMN_STR(s)->len);
          e->dirty = 1;
        }
        FMN_RC_DROP(s);
        return;
      }
      /* fall through: the value attribute */ }
      /* FALLTHROUGH */
    case 'S': {
      fmn_ref s;
      if (fmn_vdom_streq(key, "value") && v->tag == FMN_TAG_STRING) {      /* the guard: unchanged when .value already equals it */
        fmn_vdom_attr *a = fmn_vdom_attr_find(e, "value");
        int on = 0;
        const char *cur = a != NULL ? a->value.p : "";
        int64_t curn = a != NULL ? a->value.n : 0;
        if (a == NULL && r->kind == 'V') { (void)fmn_vdom_input_value_attr(e, &on); if (on) { cur = "on"; curn = 2; } }
        if (curn == FMN_STR(v)->len && (curn == 0 || memcmp(cur, FMN_STR(v)->data, (size_t)curn) == 0)) return;
      }
      s = fmn_vdom_to_string(v);
      fmn_vdom_set_attr_s(e, r->attr, s);
      FMN_RC_DROP(s);
      return; }
    case 'B': if (fmn_vdom_truthy(v)) { if (fmn_vdom_attr_find(e, r->attr) == NULL) fmn_vdom_set_attr_c(e, r->attr, ""); else fmn_vdom_set_attr_c(e, r->attr, ""); } else fmn_vdom_attr_remove(e, r->attr); return;
    case 'H':
      if (v->tag == FMN_TAG_STRING && fmn_vdom_ieq(FMN_STR(v)->data, FMN_STR(v)->len, "until-found")) fmn_vdom_set_attr_c(e, r->attr, "until-found");
      else if (fmn_vdom_truthy(v)) fmn_vdom_set_attr_c(e, r->attr, "");
      else fmn_vdom_attr_remove(e, r->attr);
      return;
    case 'T': fmn_vdom_set_attr_c(e, r->attr, fmn_vdom_truthy(v) ? "true" : "false"); return;
    case 'Y': fmn_vdom_set_attr_c(e, r->attr, fmn_vdom_truthy(v) ? "yes" : "no"); return;
    case 'C': {
      fmn_ref s = fmn_vdom_to_string(v);
      const char *p = FMN_STR(s)->data;
      int64_t n = FMN_STR(s)->len;
      if (fmn_vdom_ieq(p, n, "true")) fmn_vdom_set_attr_c(e, r->attr, "true");
      else if (fmn_vdom_ieq(p, n, "false")) fmn_vdom_set_attr_c(e, r->attr, "false");
      else if (fmn_vdom_ieq(p, n, "plaintext-only")) fmn_vdom_set_attr_c(e, r->attr, "plaintext-only");
      else if (fmn_vdom_ieq(p, n, "inherit")) fmn_vdom_attr_remove(e, r->attr);
      FMN_RC_DROP(s);
      return; }
    case 'L': {
      if (fmn_vdom_streq(key, "value") && v->tag != FMN_TAG_STRING && fmn_vdom_to_number(v) == 0.0 && fmn_vdom_attr_find(e, "value") == NULL) return;   /* li: .value is 0 */
      fmn_vdom_set_attr_num(e, r->attr, (double)fmn_vdom_to_int32(fmn_vdom_to_number(v)), 1);
      return; }
    case 'U': {
      double d = fmn_vdom_to_number(v);
      int64_t u = fmn_vdom_to_int32(d);
      if (u < 0) u += 4294967296LL;
      if (u > 2147483647) u = 0;
      fmn_vdom_set_attr_num(e, r->attr, (double)u, 1);
      return; }
    case 'D': {
      double d = fmn_vdom_to_number(v);
      if (d == d && d != INFINITY && d != -INFINITY) fmn_vdom_set_attr_num(e, r->attr, d, 0);
      return; }
    default: return;
    }
  }
}

static void fmn_vdom_apply_facts(fmn_vdom_el *e, fmn_ref facts) {
  fmn_vdom_facts *f = (fmn_vdom_facts *)facts;
  int64_t i, j, n = fmn_json_len(f->keys);
  for (i = 0; i < n; i++) {
    fmn_ref k = fmn_json_at(f->keys, i), v = fmn_json_at(f->vals, i);
    if (v->tag == FMN_TAG_VD_MAP) {
      fmn_vdom_map_o *m = FMN_VD_MAPO(v);
      int64_t mn = fmn_json_len(m->keys);
      for (j = 0; j < mn; j++) {
        fmn_ref mk = fmn_json_at(m->keys, j), mv = fmn_json_at(m->vals, j);
        switch (m->kind) {
        case FMN_VD_STYLE: fmn_vdom_set_style(e, mk, mv); break;
        case FMN_VD_ATTR: fmn_vdom_set_attr(e, FMN_STR(mk)->data, FMN_STR(mk)->len, FMN_STR(mv)->data, FMN_STR(mv)->len); break;
        case FMN_VD_ATTR_NS: fmn_vdom_set_attr_ns(e, ((fmn_vdom_nsval *)mv)->ns, mk, ((fmn_vdom_nsval *)mv)->value); break;
        default: break;         /* events: listeners, no attribute */
        }
      }
    } else fmn_vdom_set_prop(e, k, v);
  }
}

static void fmn_vdom_escape(fmn_sb *b, const char *p, int64_t n, int attr) {
  int64_t i, s = 0;
  for (i = 0; i < n; i++) {
    const char *rep = NULL;
    int64_t w = 1;
    unsigned char c = (unsigned char)p[i];
    if (c == '&') rep = "&amp;";
    else if (c == 0xC2 && i + 1 < n && (unsigned char)p[i + 1] == 0xA0) { rep = "&nbsp;"; w = 2; }
    else if (attr && c == '"') rep = "&quot;";
    else if (!attr && c == '<') rep = "&lt;";
    else if (!attr && c == '>') rep = "&gt;";
    if (rep != NULL) { fmn_sb_putn(b, p + s, i - s); fmn_sb_puts(b, rep); s = i + w; i += w - 1; }
  }
  fmn_sb_putn(b, p + s, n - s);
}
static int fmn_vdom_one_of(const char *local, const char *list) { return fmn_vdom_tag_in(local, list); }

static void fmn_vdom_html(fmn_sb *b, fmn_ref node, int rawParent);
static void fmn_vdom_html_element(fmn_sb *b, fmn_ref node) {
  fmn_vdom_node_o *o = FMN_VD_NODE(node);
  fmn_vdom_el e;
  int64_t i, n;
  int raw;
  memset(&e, 0, sizeof(e));
  e.styleAt = -1;
  if (FMN_STR(o->ns)->len == 0) {                    /* createElement: lowercase in an HTML document */
    e.html = 1;
    e.local = fmn_vdom_cdup(FMN_STR(o->tag)->data, FMN_STR(o->tag)->len);
    for (i = 0; e.local[i]; i++) e.local[i] = (char)fmn_vdom_lower((unsigned char)e.local[i]);
  } else {                                           /* createElementNS: serialized by its qualified name as written (as jsdom) */
    e.html = fmn_vdom_streq(o->ns, FMN_VD_NS_HTML);
    e.svg = fmn_vdom_streq(o->ns, FMN_VD_NS_SVG);
    e.local = fmn_vdom_cdup(FMN_STR(o->tag)->data, FMN_STR(o->tag)->len);
  }
  fmn_vdom_apply_facts(&e, o->facts);
  if (e.html && e.dirty && strcmp(e.local, "input") == 0) {        /* the live value of an input in the value mode */
    int on;
    if (!fmn_vdom_input_value_attr(&e, &on)) fmn_vdom_set_attr(&e, "value", 5, e.ivalue.p, e.ivalue.n);
  }
  fmn_sb_puts(b, "<");
  fmn_sb_puts(b, e.local);
  for (i = 0; i < e.n; i++) {
    fmn_vdom_attr *a = &e.a[i];
    fmn_sb_puts(b, " ");
    if (a->ns == NULL) fmn_sb_puts(b, a->local);
    else if (fmn_vdom_streq(a->ns, FMN_VD_NS_XML)) { fmn_sb_puts(b, "xml:"); fmn_sb_puts(b, a->local); }
    else if (fmn_vdom_streq(a->ns, FMN_VD_NS_XMLNS)) { if (strcmp(a->local, "xmlns") != 0) fmn_sb_puts(b, "xmlns:"); fmn_sb_puts(b, a->local); }
    else if (fmn_vdom_streq(a->ns, FMN_VD_NS_XLINK)) { fmn_sb_puts(b, "xlink:"); fmn_sb_puts(b, a->local); }
    else fmn_sb_puts(b, a->qname);
    fmn_sb_puts(b, "=\"");
    fmn_vdom_escape(b, a->value.p, a->value.n, 1);
    fmn_sb_puts(b, "\"");
    free(a->qname); free(a->local); free(a->value.p);
  }
  free(e.a);
  free(e.ivalue.p);
  for (i = 0; i < e.style.n; i++) { FMN_RC_DROP(e.style.k[i]); FMN_RC_DROP(e.style.v[i]); }
  free(e.style.k); free(e.style.v);
  fmn_sb_puts(b, ">");
  if (e.html && fmn_vdom_one_of(e.local, " area base basefont bgsound br col embed frame hr img input keygen link meta param source track wbr ")) { if (e.text != NULL) FMN_RC_DROP(e.text); free(e.local); return; }
  raw = e.html && fmn_vdom_one_of(e.local, " style script xmp iframe noembed noframes plaintext noscript ");
  if (e.area != NULL) fmn_vdom_escape(b, FMN_STR(e.area)->data, FMN_STR(e.area)->len, 0);       /* a textarea's value replaces its content */
  else if (!(e.html && strcmp(e.local, "template") == 0)) {  /* a template serializes its (empty) content, not its children */
    if (e.text != NULL) {
      if (raw) fmn_sb_putn(b, FMN_STR(e.text)->data, FMN_STR(e.text)->len);
      else fmn_vdom_escape(b, FMN_STR(e.text)->data, FMN_STR(e.text)->len, 0);
    }
    n = fmn_json_len(o->kids);
    for (i = 0; i < n; i++) fmn_vdom_html(b, fmn_json_at(o->kids, i), raw);
  }
  fmn_sb_puts(b, "</");
  fmn_sb_puts(b, e.local);
  fmn_sb_puts(b, ">");
  if (e.text != NULL) FMN_RC_DROP(e.text);
  if (e.area != NULL) FMN_RC_DROP(e.area);
  free(e.local);
}
static void fmn_vdom_html(fmn_sb *b, fmn_ref node, int rawParent) {
  switch (node->tag) {
  case FMN_TAG_VD_TEXT: {
    fmn_ref s = ((fmn_vdom_text_o *)node)->text;
    if (rawParent) fmn_sb_putn(b, FMN_STR(s)->data, FMN_STR(s)->len);
    else fmn_vdom_escape(b, FMN_STR(s)->data, FMN_STR(s)->len, 0);
    break; }
  case FMN_TAG_VD_TAGGER: fmn_vdom_html(b, ((fmn_vdom_tagger *)node)->node, rawParent); break;
  case FMN_TAG_VD_THUNK: fmn_vdom_html(b, fmn_vdom_force(node), rawParent); break;
  case FMN_TAG_VD_NODE: case FMN_TAG_VD_KEYED: fmn_vdom_html_element(b, node); break;
  default: break;
  }
}
/* the HTML of a node (borrowed) */
static fmn_ref fmn_vdom_to_html(fmn_ref node) {
  fmn_sb b;
  fmn_sb_init(&b);
  fmn_vdom_html(&b, node, 0);
  return fmn_sb_str(&b);
}
/* the static view program (main : Html msg): print its HTML and a newline */
static void fmn_vdom_print_html(fmn_ref node) {
  fmn_ref s = fmn_vdom_to_html(node);
  fwrite(FMN_STR(s)->data, 1, (size_t)FMN_STR(s)->len, stdout);
  fputc('\n', stdout);
  fflush(stdout);
  FMN_RC_DROP(s);
}
