/* DOM-c (docs/DOM-DESIGN.md section 7): the events of a browser program. Emitted after runtime/fmn_vdom_diff.h into browser programs,
   whose generated C defines fmn_browser_send (Elm's sendToApp: the message as a word, into fmn_app_step).

   Ids. The patch buffer names a handler (an EVENT fact, with its mapAttribute facts) and a chain of taggers (the functions of nested
   Html.map nodes, outermost first) by an id. The table keeps what an id names alive until the shim releases the id: when it replaces a
   listener's handler or a tagger, or when the listener or the eventNode object that holds it is collected (FinalizationRegistry), as
   Elm's listeners and eventNode objects keep their handler and taggers. fmn_browser_stop releases the rest. Natively no shim reads the
   buffer: every frame's ids are released after it.

   Events. The shim calls fmn_wasm_event_decode(handler id, JSON) with a snapshot of the event: an object of the host is a "partial"
   object, the JSON object whose key "\u0000" holds [path, own, all] (the path from the event to it; once asked for, the lists of
   its own enumerable keys and of every enumerable key, else null) and the fields read so far; a field the host object lacks is
   the "absent" object {"\u0000": null}. fmn_vdev_run is Json.Decode's interpreter (runtime/fmn_json.h fmn_jd_run)
   that records a miss where a decoder reads past the snapshot: a field not in a partial object, or the keys of one (keyValuePairs,
   dict, keys, value). With misses the result is dropped and the shim extends the snapshot and calls again (a decoder is pure). Then:
   the Handler's value gives the message, stopPropagation and preventDefault as in _VirtualDom_makeCallback (through the Elm
   functions of the EVH, overlay/FmnOverlayBrowser.elm), the mapAttribute functions apply innermost first, and the message waits.
   The shim calls stopPropagation and preventDefault, then fmn_wasm_event_send with the tagger chain ids of the listener's eventNode
   chain (innermost first): each chain applies innermost first, then fmn_browser_send, with isSync = stopPropagation.
   FIX-r2c (R2 #1): each decoded message waits under its own ticket (the decode's result is ticket << 3 | flags), and the send names
   it: the shim may hold several sends while WASM-yield work is queued, and each must deliver its own event's message. */

#define FMN_VDEV_FACT 1
#define FMN_VDEV_CHAIN 2

static void fmn_browser_send(fmn_word w);                /* the generated C: sendToApp (the message word consumed) */

typedef struct fmn_vdev_chain { int n; fmn_ref *f; char *cin, *cout; } fmn_vdev_chain;
typedef struct fmn_vdev_slot { int kind; void *obj; uint32_t next; } fmn_vdev_slot;
static fmn_vdev_slot *fmn_vdev_tab;                       /* slot i is id i + 1 */
static FMN_UNUSED uint32_t fmn_vdev_cap, fmn_vdev_len, fmn_vdev_free, fmn_vdev_live;    /* free: a list of free slots through next (id, 0 none) */

static uint32_t fmn_vdev_new(int kind, void *obj) {
  uint32_t id;
  if (fmn_vdev_free != 0) { id = fmn_vdev_free; fmn_vdev_free = fmn_vdev_tab[id - 1].next; }
  else {
    if (fmn_vdev_len == fmn_vdev_cap) {
      fmn_vdev_cap = fmn_vdev_cap ? 2 * fmn_vdev_cap : 256;
      fmn_vdev_tab = (fmn_vdev_slot *)realloc(fmn_vdev_tab, (size_t)fmn_vdev_cap * sizeof(fmn_vdev_slot));
      if (fmn_vdev_tab == NULL) fmn_oom();
    }
    id = ++fmn_vdev_len;
  }
  fmn_vdev_tab[id - 1].kind = kind; fmn_vdev_tab[id - 1].obj = obj; fmn_vdev_tab[id - 1].next = 0;
  fmn_vdev_live++;
  return id;
}
static void *fmn_vdev_get(uint32_t id, int kind) {
  if (id == 0 || id > fmn_vdev_len || fmn_vdev_tab[id - 1].kind != kind) return NULL;
  return fmn_vdev_tab[id - 1].obj;
}
static FMN_UNUSED void fmn_vdev_release(uint32_t id) {
  fmn_vdev_slot *s;
  if (id == 0 || id > fmn_vdev_len || fmn_vdev_tab[id - 1].kind == 0) return;
  s = &fmn_vdev_tab[id - 1];
  if (s->kind == FMN_VDEV_FACT) FMN_RC_DROP((fmn_ref)s->obj);
  else {
    fmn_vdev_chain *c = (fmn_vdev_chain *)s->obj;
    int i;
    for (i = 0; i < c->n; i++) FMN_RC_DROP(c->f[i]);
    free(c->f); free(c->cin); free(c->cout); free(c);
  }
  s->kind = 0; s->obj = NULL; s->next = fmn_vdev_free; fmn_vdev_free = id;
  fmn_vdev_live--;
}
static uint32_t fmn_vdev_fact_id(fmn_ref fact) { FMN_RC_DUP(fact); return fmn_vdev_new(FMN_VDEV_FACT, fact); }
/* the functions of the nested TAGGER nodes from t down, outermost first (Elm's tagger array) */
static uint32_t fmn_vdev_chain_id(fmn_ref t) {
  fmn_vdev_chain *c = (fmn_vdev_chain *)fmn_vdb_xalloc(sizeof(fmn_vdev_chain));
  fmn_ref u;
  int n = 0, i;
  for (u = t; u->tag == FMN_TAG_VD_TAGGER; u = ((fmn_vdom_tagger *)u)->node) n++;
  c->n = n;
  c->f = (fmn_ref *)fmn_vdb_xalloc((size_t)n * sizeof(fmn_ref));
  c->cin = (char *)fmn_vdb_xalloc((size_t)n); c->cout = (char *)fmn_vdb_xalloc((size_t)n);
  for (u = t, i = 0; i < n; u = ((fmn_vdom_tagger *)u)->node, i++) {
    fmn_vdom_tagger *g = (fmn_vdom_tagger *)u;
    FMN_RC_DUP(g->tagger);
    c->f[i] = g->tagger; c->cin[i] = g->cin; c->cout[i] = g->cout;
  }
  return fmn_vdev_new(FMN_VDEV_CHAIN, c);
}
static void fmn_vdev_frame_done(void) {                  /* natively: nobody holds an id */
  uint32_t id;
  for (id = 1; id <= fmn_vdev_len; id++) fmn_vdev_release(id);
}

/* ---- _VirtualDom_equalEvents: the same Handler constructor and decoders equal by elm/json's _Json_equality (functions and the
        constants of succeed and null by ===); a mapped event: the same function (Elm compares its map decoder) ---- */
static int fmn_vdev_word_same(char code, fmn_word a, fmn_word b) {
  switch (code) {
  case 'p': return fmn_vdb_same(a.p, b.p);
  case 'd': return a.d == b.d;
  case 'i': return a.i == b.i;
  case 'c': return a.c == b.c;
  default: return a.b == b.b;
  }
}
static int fmn_vdev_jd_same(fmn_ref x, fmn_ref y) {
  fmn_jdec *a = FMN_JDEC(x), *b = FMN_JDEC(y);
  if (x == y) return 1;
  if (a->kind != b->kind) return 0;
  switch (a->kind) {
  case FMN_JD_NULL: case FMN_JD_SUCCEED:
    if (a->code != b->code) return 0;
    return a->code == 'p' ? fmn_vdb_same(a->a, b->a) : fmn_vdev_word_same(a->code, a->w, b->w);
  case FMN_JD_FAIL: return fmn_vdb_streq(a->a, b->a);
  case FMN_JD_LIST: case FMN_JD_ARRAY: case FMN_JD_VALUES: return fmn_vdev_jd_same(a->a, b->a);
  case FMN_JD_FIELD: return fmn_vdb_streq(a->a, b->a) && fmn_vdev_jd_same(a->b, b->b);
  case FMN_JD_INDEX: return a->n == b->n && fmn_vdev_jd_same(a->a, b->a);
  case FMN_JD_ONEOF: {
    fmn_ref p = a->a, q = b->a;
    for (; p->tag != 0u && q->tag != 0u; p = ((fmn_us_cell *)p)->f1, q = ((fmn_us_cell *)q)->f1)
      if (!fmn_vdev_jd_same(((fmn_us_cell *)p)->f0, ((fmn_us_cell *)q)->f0)) return 0;
    return p->tag == 0u && q->tag == 0u; }
  case FMN_JD_MAP1: case FMN_JD_ANDTHEN: return fmn_vdb_same(a->a, b->a) && fmn_vdev_jd_same(a->b, b->b);
  case FMN_JD_MAP2: return fmn_vdb_same(a->a, b->a) && fmn_vdev_jd_same(a->b, b->b) && fmn_vdev_jd_same(a->c, b->c);
  default: return 0;                                     /* the primitives are one static object each: x == y above */
  }
}
static int fmn_vdev_event_same(fmn_ref x, fmn_ref y) {
  fmn_ref hx, hy;
  if (x == y) return 1;
  if (x->nptr != y->nptr) return 0;
  if (x->nptr == 3) return fmn_vdb_same(FMN_VD_FACT(x)->tagger, FMN_VD_FACT(y)->tagger) && fmn_vdev_event_same(FMN_VD_FACT(x)->value, FMN_VD_FACT(y)->value);
  hx = fmn_vdb_handler(x); hy = fmn_vdb_handler(y);
  return hx == hy || (hx->tag == hy->tag && fmn_vdev_jd_same(((fmn_vdom_cell2 *)hx)->f0, ((fmn_vdom_cell2 *)hy)->f0));
}

/* ---- the snapshot: partial and absent objects, and the misses ---- */
static fmn_sb fmn_vdev_miss;          /* the misses as JSON: [[path..., key], ...]; key null: its own keys (as elm/json's keyValuePairs
                                         reads them), true: every enumerable key (Decode.value) */
static int fmn_vdev_nmiss;
static int fmn_vdev_is_marker(fmn_ref k) { return FMN_STR(k)->len == 1 && FMN_STR(k)->data[0] == 0; }
static fmn_ref fmn_vdev_marker(fmn_ref v) {               /* a partial object's [path, own, all], else NULL */
  fmn_ref keys;
  int64_t i, n;
  if (v->tag != FMN_TAG_JOBJ) return NULL;
  keys = ((fmn_jobj *)v)->keys; n = fmn_json_len(keys);
  for (i = 0; i < n; i++)
    if (fmn_vdev_is_marker(fmn_json_at(keys, i))) {
      fmn_ref m = fmn_json_at(((fmn_jobj *)v)->vals, i);
      return m->tag == FMN_TAG_VEC_REF && fmn_json_len(m) == 3 ? m : NULL;
    }
  return NULL;
}
/* the object as Elm sees it through a key list (own or all): those keys in that order (JavaScript's), their values (owned) */
static fmn_ref fmn_vdev_view(fmn_ref obj, fmn_ref list) {
  int64_t n = fmn_json_len(list), i;
  fmn_ref keys = fmn_ja_new(n, FMN_TAG_VEC_REF), vals = fmn_ja_new(n, FMN_TAG_VEC_REF);
  for (i = 0; i < n; i++) {
    fmn_ref k = fmn_json_at(list, i);
    int64_t j = fmn_json_find_key(((fmn_jobj *)obj)->keys, k);
    fmn_ref v = j >= 0 ? fmn_json_at(((fmn_jobj *)obj)->vals, j) : &fmn_json_null_obj;
    FMN_RC_DUP(k); FMN_RC_DUP(v);
    fmn_ja_data(keys)[i].p = k; fmn_ja_data(vals)[i].p = v;
  }
  return fmn_json_obj_new(keys, vals);
}
static int fmn_vdev_absent(fmn_ref v) {
  return v->tag == FMN_TAG_JOBJ && fmn_json_len(((fmn_jobj *)v)->keys) == 1 && fmn_vdev_is_marker(fmn_json_at(((fmn_jobj *)v)->keys, 0))
         && fmn_json_at(((fmn_jobj *)v)->vals, 0)->tag == FMN_TAG_JNULL;
}
static void fmn_vdev_record(fmn_ref path, fmn_ref key, int all) {  /* key NULL: the keys (all: every enumerable one) */
  fmn_ref t = fmn_json_encode(0, path);
  int64_t n = FMN_STR(t)->len;
  fmn_sb_puts(&fmn_vdev_miss, fmn_vdev_nmiss++ ? "," : "[");
  fmn_sb_putn(&fmn_vdev_miss, FMN_STR(t)->data, n - 1);   /* without its ']' */
  if (n > 2) fmn_sb_puts(&fmn_vdev_miss, ",");
  if (key == NULL) fmn_sb_puts(&fmn_vdev_miss, all ? "true" : "null");
  else { fmn_ref k = fmn_json_encode(0, key); fmn_sb_putn(&fmn_vdev_miss, FMN_STR(k)->data, FMN_STR(k)->len); FMN_RC_DROP(k); }
  fmn_sb_puts(&fmn_vdev_miss, "]");
  FMN_RC_DROP(t);
}

/* ---- fmn_jd_run with the misses (dec and val borrowed; NULL and *out on success, else an owned Error) ---- */
static fmn_ref fmn_vdev_run(fmn_ref dec, fmn_ref val, fmn_word *out, char *code);

static fmn_ref fmn_vdev_run_seq(fmn_ref sub, fmn_ref arr, fmn_ref keys, fmn_word *out) {
  int64_t n = fmn_json_len(arr), i;
  fmn_word *xs = (fmn_word *)malloc((size_t)(n + 1) * sizeof(fmn_word));
  char ec = 'p';
  fmn_ref list;
  if (xs == NULL) fmn_oom();
  for (i = 0; i < n; i++) {
    fmn_ref err = fmn_vdev_run(sub, fmn_json_at(arr, i), &xs[i], &ec);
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

static fmn_ref fmn_vdev_missing_field(fmn_jdec *d, fmn_ref val) {
  fmn_sb b;
  fmn_sb_init(&b);
  fmn_sb_puts(&b, "Expecting an OBJECT with a field named `");
  fmn_sb_putn(&b, FMN_STR(d->a)->data, FMN_STR(d->a)->len);
  fmn_sb_puts(&b, "`");
  return fmn_jd_failure(fmn_sb_str(&b), val);
}

static fmn_ref fmn_vdev_run(fmn_ref dec, fmn_ref val, fmn_word *out, char *code) {
  fmn_jdec *d = FMN_JDEC(dec);
  fmn_ref e;
  switch (d->kind) {
  case FMN_JD_KEYS: case FMN_JD_VALUES: {              /* keyValuePairs, dict: the own keys (elm/json's hasOwnProperty) */
    fmn_ref m = fmn_vdev_marker(val), view;
    out->i = 0; *code = d->code;
    if (m != NULL && fmn_json_at(m, 1)->tag != FMN_TAG_VEC_REF) {
      fmn_vdev_record(fmn_json_at(m, 0), NULL, 0);
      return fmn_jd_expecting("the keys of the event's object", val);
    }
    view = m != NULL ? fmn_vdev_view(val, fmn_json_at(m, 1)) : val;
    if (d->kind == FMN_JD_KEYS) e = fmn_jd_run(dec, view, out, code);
    else if (view->tag != FMN_TAG_JOBJ) e = fmn_jd_expecting("an OBJECT", view);
    else e = fmn_vdev_run_seq(d->a, ((fmn_jobj *)view)->vals, ((fmn_jobj *)view)->keys, out);
    if (m != NULL) FMN_RC_DROP(view);
    return e; }
  case FMN_JD_VALUE: {                                   /* Decode.value: every enumerable key, one level */
    fmn_ref m = fmn_vdev_marker(val);
    if (m == NULL) return fmn_jd_run(dec, val, out, code);
    *code = d->code;
    if (fmn_json_at(m, 2)->tag != FMN_TAG_VEC_REF) { fmn_vdev_record(fmn_json_at(m, 0), NULL, 1); FMN_RC_DUP(val); out->p = val; return NULL; }
    out->p = fmn_vdev_view(val, fmn_json_at(m, 2));
    return NULL; }
  case FMN_JD_LIST: case FMN_JD_ARRAY:
    out->i = 0; *code = d->code;
    if (val->tag != FMN_TAG_VEC_REF) return fmn_jd_expecting(d->kind == FMN_JD_LIST ? "a LIST" : "an ARRAY", val);
    return fmn_vdev_run_seq(d->a, val, NULL, out);
  case FMN_JD_FIELD: {
    int64_t i = val->tag == FMN_TAG_JOBJ ? fmn_json_find_key(((fmn_jobj *)val)->keys, d->a) : -1;
    fmn_ref err;
    out->i = 0; *code = d->code;
    if (val->tag == FMN_TAG_VEC_REF) {                /* L36: an array has the fields "length" and its indices */
      int64_t ix = fmn_json_index_key(d->a);
      if (ix >= 0 && ix < fmn_json_len(val)) {
        err = fmn_vdev_run(d->b, fmn_json_at(val, ix), out, code);
        return err == NULL ? NULL : fmn_jd_err_field(d->a, err);
      }
      if (FMN_STR(d->a)->len == 6 && memcmp(FMN_STR(d->a)->data, "length", 6) == 0) {
        fmn_ref len = fmn_json_int(fmn_json_len(val));
        err = fmn_vdev_run(d->b, len, out, code);
        FMN_RC_DROP(len);
        return err == NULL ? NULL : fmn_jd_err_field(d->a, err);
      }
    }
    if (i < 0) {
      fmn_ref m = fmn_vdev_marker(val);
      if (m != NULL) fmn_vdev_record(fmn_json_at(m, 0), d->a, 0);
      return fmn_vdev_missing_field(d, val);
    }
    if (fmn_vdev_absent(fmn_json_at(((fmn_jobj *)val)->vals, i))) return fmn_vdev_missing_field(d, val);
    err = fmn_vdev_run(d->b, fmn_json_at(((fmn_jobj *)val)->vals, i), out, code);
    return err == NULL ? NULL : fmn_jd_err_field(d->a, err); }
  case FMN_JD_INDEX: {
    fmn_ref err;
    out->i = 0; *code = d->code;
    if (val->tag != FMN_TAG_VEC_REF || d->n < 0 || d->n >= fmn_json_len(val)) return fmn_jd_run(dec, val, out, code);    /* its failure */
    err = fmn_vdev_run(d->a, fmn_json_at(val, d->n), out, code);
    return err == NULL ? NULL : fmn_jd_err_index(d->n, err); }
  case FMN_JD_ONEOF: {
    fmn_ref p, list, *errs = NULL;
    int64_t n = 0, cap = 0, i;
    for (p = d->a; p->tag != 0u; p = ((fmn_us_cell *)p)->f1) {
      fmn_ref err = fmn_vdev_run(((fmn_us_cell *)p)->f0, val, out, code);
      if (err == NULL) { fmn_json_drop_all(errs, n); free(errs); return NULL; }
      if (n == cap) { cap = cap == 0 ? 4 : cap * 2; errs = (fmn_ref *)realloc(errs, (size_t)cap * sizeof(fmn_ref)); if (errs == NULL) fmn_oom(); }
      errs[n++] = err;
    }
    list = fmn_nil();
    for (i = n - 1; i >= 0; i--) list = fmn_us_cons_cell(errs[i], list);
    free(errs);
    out->i = 0; *code = d->code;
    return fmn_jd_err_oneof(list); }
  case FMN_JD_MAP1: {
    fmn_word x;
    char cx;
    fmn_ref err = fmn_vdev_run(d->b, val, &x, &cx);
    if (err != NULL) { out->i = 0; *code = d->code; return err; }
    *out = fmn_ap1(d->a, cx == 'p' ? 1u : 0u, x);
    *code = d->code;
    return NULL; }
  case FMN_JD_MAP2: {
    fmn_word x, y;
    char cx, cy;
    int before = fmn_vdev_nmiss;
    fmn_ref err = fmn_vdev_run(d->b, val, &x, &cx);
    if (err != NULL) {
      if (fmn_vdev_nmiss != before) {                     /* the second one's misses too, for the next round */
        fmn_ref e2 = fmn_vdev_run(d->c, val, &y, &cy);
        if (e2 != NULL) FMN_RC_DROP(e2); else if (cy == 'p') FMN_RC_DROP(y.p);
      }
      out->i = 0; *code = d->code;
      return err;
    }
    err = fmn_vdev_run(d->c, val, &y, &cy);
    if (err != NULL) { if (cx == 'p') FMN_RC_DROP(x.p); out->i = 0; *code = d->code; return err; }
    *out = fmn_ap2(d->a, (cx == 'p' ? 1u : 0u) | (cy == 'p' ? 2u : 0u), x, y);
    *code = d->code;
    return NULL; }
  case FMN_JD_ANDTHEN: {
    fmn_word x;
    char cx;
    fmn_ref next, err = fmn_vdev_run(d->b, val, &x, &cx);
    if (err != NULL) { out->i = 0; *code = d->code; return err; }
    next = fmn_ap1(d->a, cx == 'p' ? 1u : 0u, x).p;
    err = fmn_vdev_run(next, val, out, code);
    FMN_RC_DROP(next);
    return err; }
  default:                                                /* the primitives, null, succeed, fail: as Json.Decode */
    return fmn_jd_run(dec, val, out, code);
  }
}

/* ---- decode and send ---- */
/* FIX-r2c (R2 #1): the decoded messages waiting for their sends, oldest first, each under a ticket (1 .. 2^27 - 1, wrapping) */
typedef struct fmn_vdev_wait { fmn_word msg; uint32_t ticket; char code; } fmn_vdev_wait;
static fmn_vdev_wait *fmn_vdev_waits;
static size_t fmn_vdev_nwait, fmn_vdev_capwait;
static uint32_t fmn_vdev_next_ticket;
#define FMN_VDEV_TICKETS 0x7FFFFFFu

static FMN_UNUSED uint32_t fmn_vdev_wait_add(fmn_word msg, char code) {
  if (fmn_vdev_nwait == fmn_vdev_capwait) {
    fmn_vdev_capwait = fmn_vdev_capwait ? 2 * fmn_vdev_capwait : 8;
    fmn_vdev_waits = (fmn_vdev_wait *)realloc(fmn_vdev_waits, fmn_vdev_capwait * sizeof(fmn_vdev_wait));
    if (fmn_vdev_waits == NULL) fmn_oom();
  }
  fmn_vdev_next_ticket = fmn_vdev_next_ticket >= FMN_VDEV_TICKETS ? 1 : fmn_vdev_next_ticket + 1;
  fmn_vdev_waits[fmn_vdev_nwait].msg = msg;
  fmn_vdev_waits[fmn_vdev_nwait].code = code;
  fmn_vdev_waits[fmn_vdev_nwait].ticket = fmn_vdev_next_ticket;
  fmn_vdev_nwait++;
  return fmn_vdev_next_ticket;
}
/* takes the message of `ticket` out of the table: 0 when no message waits under it */
static FMN_UNUSED int fmn_vdev_wait_take(uint32_t ticket, fmn_word *msg, char *code) {
  size_t i;
  for (i = 0; i < fmn_vdev_nwait; i++)
    if (fmn_vdev_waits[i].ticket == ticket) {
      *msg = fmn_vdev_waits[i].msg; *code = fmn_vdev_waits[i].code;
      memmove(fmn_vdev_waits + i, fmn_vdev_waits + i + 1, (fmn_vdev_nwait - i - 1) * sizeof(fmn_vdev_wait));
      fmn_vdev_nwait--;
      return 1;
    }
  return 0;
}
/* the message of `ticket` dropped unsent (Elm: a listener whose eventNode chain does not reach the root loses it) */
static FMN_UNUSED void fmn_vdev_wait_drop(uint32_t ticket) {
  fmn_word msg;
  char code;
  if (fmn_vdev_wait_take(ticket, &msg, &code) && code == 'p') FMN_RC_DROP(msg.p);
}
static void fmn_vdev_drop_msg(void) {                     /* every waiting message (stop) */
  size_t i;
  for (i = 0; i < fmn_vdev_nwait; i++) if (fmn_vdev_waits[i].code == 'p') FMN_RC_DROP(fmn_vdev_waits[i].msg.p);
  free(fmn_vdev_waits); fmn_vdev_waits = NULL;
  fmn_vdev_nwait = fmn_vdev_capwait = 0;
}
static fmn_word fmn_vdev_dup(fmn_word w, char code) { if (code == 'p') FMN_RC_DUP(w.p); return w; }
#define FMN_VDEV_MASK(c) ((c) == 'p' ? 1u : 0u)

/* the handler `hid` on the event (Json text of n bytes): -1 misses (fmn_vdev_misses), 0 nothing to do (an unknown handler, a failed
   decoder), else ticket << 3 | 1 | 2 stopPropagation | 4 preventDefault, and the message waits for fmn_vdev_send of that ticket */
static FMN_UNUSED int fmn_vdev_decode(uint32_t hid, const char *json, size_t n) {
  fmn_ref fact = (fmn_ref)fmn_vdev_get(hid, FMN_VDEV_FACT), inner, h, text, ev, err, maps[64];
  fmn_vdom_evh *evh;
  fmn_word v, msg;
  char code, cmsg;
  int kind, nm = 0, i, stop = 0, prevent = 0;
  uint32_t ticket;
  free(fmn_vdev_miss.p); fmn_sb_init(&fmn_vdev_miss); fmn_vdev_nmiss = 0;
  if (fact == NULL) return 0;
  for (inner = fact; inner->nptr == 3; inner = FMN_VD_FACT(inner)->value) if (nm < 64) maps[nm++] = inner;
  if (nm >= 64) return 0;
  h = FMN_VD_FACT(inner)->value;
  if (h->tag != FMN_TAG_VD_EVH) return 0;                 /* the kernel's `on` (no overlay): no reader of its value */
  evh = (fmn_vdom_evh *)h;
  kind = (int)evh->handler->tag;
  text = fmn_str_new(json, (int64_t)n);
  ev = fmn_json_parse(text);
  FMN_RC_DROP(text);
  if (ev == NULL) return 0;
  err = fmn_vdev_run(((fmn_vdom_cell2 *)evh->handler)->f0, ev, &v, &code);
  FMN_RC_DROP(ev);
  if (fmn_vdev_nmiss != 0) {
    if (err != NULL) FMN_RC_DROP(err); else if (code == 'p') FMN_RC_DROP(v.p);
    fmn_sb_puts(&fmn_vdev_miss, "]");
    return -1;
  }
  if (err != NULL) { FMN_RC_DROP(err); return 0; }
  cmsg = evh->cmsg;
  switch (kind) {                                         /* 0 Normal, 1 MayStopPropagation, 2 MayPreventDefault, 3 Custom */
  case 0: msg = v; break;
  case 1: case 2: {
    fmn_word b;
    msg = fmn_ap1(evh->first, 1u, fmn_vdev_dup(v, 'p'));
    b = fmn_ap1(evh->second, 1u, v);
    if (kind == 1) stop = b.b != 0; else prevent = b.b != 0;
    break; }
  default:
    msg = fmn_ap1(evh->message, 1u, fmn_vdev_dup(v, 'p'));
    stop = fmn_ap1(evh->stop, 1u, fmn_vdev_dup(v, 'p')).b != 0;
    prevent = fmn_ap1(evh->prevent, 1u, v).b != 0;
    break;
  }
  for (i = nm - 1; i >= 0; i--) {                         /* mapAttribute: the innermost function first */
    fmn_vdom_fact *m = FMN_VD_FACT(maps[i]);
    msg = fmn_ap1(m->tagger, FMN_VDEV_MASK(m->cin), msg);
    cmsg = m->cout;
  }
  ticket = fmn_vdev_wait_add(msg, cmsg);
  return (int)(ticket << 3) | 1 | (stop ? 2 : 0) | (prevent ? 4 : 0);
}

/* the message waiting under `ticket` (a decode's result >> 3) through the tagger chains (ids, innermost eventNode first), then
   sendToApp; sync: Elm's isSync. An unknown ticket (dropped by stop) sends nothing. */
static FMN_UNUSED void fmn_vdev_send(uint32_t ticket, const uint32_t *chains, size_t nc, int sync) {
  fmn_word msg;
  char code;
  size_t k;
  if (!fmn_vdev_wait_take(ticket, &msg, &code)) return;
  for (k = 0; k < nc; k++) {
    fmn_vdev_chain *c = (fmn_vdev_chain *)fmn_vdev_get(chains[k], FMN_VDEV_CHAIN);
    int i;
    if (c == NULL) {                                      /* released: Elm would still hold it; the message is dropped */
      if (code == 'p') FMN_RC_DROP(msg.p);
      return;
    }
    for (i = c->n - 1; i >= 0; i--) msg = fmn_ap1(c->f[i], FMN_VDEV_MASK(c->cin[i]), msg);
    if (c->n > 0) code = c->cout[0];
  }
  fmn_browser_sync = sync;
  fmn_browser_send(msg);
  fmn_browser_sync = 0;
}

static void fmn_vdev_stop(void) {
  uint32_t id;
  fmn_vdev_drop_msg();
  for (id = 1; id <= fmn_vdev_len; id++) fmn_vdev_release(id);
  free(fmn_vdev_tab); fmn_vdev_tab = NULL;
  fmn_vdev_cap = fmn_vdev_len = fmn_vdev_free = 0;
  free(fmn_vdev_miss.p); fmn_vdev_miss.p = NULL; fmn_vdev_miss.n = fmn_vdev_miss.cap = 0; fmn_vdev_nmiss = 0;
}

#ifndef FMN_WASM_REACTOR
/* ---- natively (tests): FMN_DOM_EVENTS=file replays the listener calls of a WASM run (firmiana-tools/dom/drive.mjs with
        FMN_EVENT_TRACE): a line "type<TAB>path<TAB>json", path the child positions of the listener's node (comma separated, "" the
        root), json the event's last snapshot. The node is found in the node drawn last (taggers and thunks are their node's DOM
        node; the taggers on the way are the listener's eventNode chain), then the handler of that type decodes and sends. Natively
        every update draws at once, so the node drawn last may not be the one the WASM run had: a missing node or handler, or a
        snapshot without what the decoder reads, skips the line. Run by the empty event loop of a program without effects. ---- */
static int fmn_vdev_replay_one(char *line) {
  char *path = strchr(line, '\t'), *json, *p;
  fmn_ref n = fmn_browser_curr, facts, ev = NULL, cat = fmn_vdom_sstr_ref(1 + FMN_VD_EVENT);
  uint32_t chains[64], hid;
  size_t nc = 0, k;
  int64_t i, m;
  int r;
  if (path == NULL || n == NULL) { FMN_RC_DROP(cat); return 0; }
  *path++ = 0;
  json = strchr(path, '\t');
  if (json == NULL) { FMN_RC_DROP(cat); return 0; }
  *json++ = 0;
  for (p = path;;) {
    while (n->tag == FMN_TAG_VD_TAGGER || n->tag == FMN_TAG_VD_THUNK) {
      if (n->tag == FMN_TAG_VD_THUNK) { n = fmn_vdom_force(n); continue; }
      if (nc < 64) chains[nc++] = fmn_vdev_chain_id(n);
      while (n->tag == FMN_TAG_VD_TAGGER) n = ((fmn_vdom_tagger *)n)->node;
    }
    if (*p == 0) break;
    if (n->tag != FMN_TAG_VD_NODE && n->tag != FMN_TAG_VD_KEYED) { FMN_RC_DROP(cat); return 0; }
    i = strtoll(p, &p, 10);
    if (i < 0 || i >= fmn_ja_length(FMN_VD_NODE(n)->kids)) { FMN_RC_DROP(cat); return 0; }
    n = fmn_ja_data(FMN_VD_NODE(n)->kids)[i].p;
    if (*p == ',') p++;
  }
  if (n->tag != FMN_TAG_VD_NODE && n->tag != FMN_TAG_VD_KEYED) { FMN_RC_DROP(cat); return 0; }
  facts = FMN_VD_NODE(n)->facts;
  m = fmn_ja_length(((fmn_vdom_facts *)facts)->keys);
  for (i = 0; i < m; i++)
    if (fmn_vdb_streq(fmn_ja_data(((fmn_vdom_facts *)facts)->keys)[i].p, cat)) {
      fmn_ref map = fmn_ja_data(((fmn_vdom_facts *)facts)->vals)[i].p, t = fmn_str_new(line, (int64_t)strlen(line));
      int64_t j = fmn_vdb_find(FMN_VD_MAPO(map)->keys, t);
      FMN_RC_DROP(t);
      if (j >= 0) ev = fmn_ja_data(FMN_VD_MAPO(map)->vals)[j].p;
    }
  FMN_RC_DROP(cat);
  if (ev == NULL) return 0;
  hid = fmn_vdev_fact_id(ev);
  r = fmn_vdev_decode(hid, json, strlen(json));
  if (r < 0) return 0;
  for (k = 0; k < nc / 2; k++) { uint32_t t = chains[k]; chains[k] = chains[nc - 1 - k]; chains[nc - 1 - k] = t; }   /* innermost first */
  if (r > 0) fmn_vdev_send((uint32_t)r >> 3, chains, nc, (r & 2) != 0);
  return 1;
}
/* DOM-d: the trace has a time and a kind per line: "ms<TAB>E<TAB>type<TAB>path<TAB>json" (a listener of the view, as above),
   "ms G type target json" (a Browser.Events listener: target d or w), "ms F" (an animation frame), "ms U" (popstate: onUrlChange),
   "ms R href" (a link the application diverted), "ms D ok text" (the answer to the oldest Browser.Dom call). A program with effects runs each line in its event loop before the first timer due
   after it (runtime/fmn_sched.h, patched by Firmiana.Mono.BrowserFx.patchReplay; FMN_TIME's virtual clock is the trace's time); one
   without runs them all after init. G and F go to runtime/fmn_browser.h through these hooks (set when it has a listener or a request). */
static int (*fmn_vdev_global_fn)(const char *type, char target, const char *json);
static int (*fmn_vdev_frame_fn)(double ms);
static int (*fmn_vdev_dom_fn)(int ok, const char *text);
static FILE *fmn_vdev_trace;
static int fmn_vdev_trace_state;                          /* 0 not opened, 1 reading, 2 done */
static fmn_sb fmn_vdev_line;                              /* the next line (NUL terminated), when fmn_vdev_line_ms >= 0 */
static double fmn_vdev_line_ms = -1;
static long fmn_vdev_ran, fmn_vdev_skipped;

/* the time of the next line of the trace, or -1 when there is none (the report is printed then) */
static FMN_UNUSED double fmn_browser_replay_at(void) {
  int c;
  if (fmn_vdev_line_ms >= 0) return fmn_vdev_line_ms;
  if (fmn_vdev_trace_state == 0) {
    const char *f = getenv("FMN_DOM_EVENTS");
    fmn_vdev_trace = f != NULL ? fopen(f, "r") : NULL;
    fmn_vdev_trace_state = fmn_vdev_trace != NULL ? 1 : 2;
  }
  while (fmn_vdev_trace_state == 1) {
    free(fmn_vdev_line.p);
    fmn_sb_init(&fmn_vdev_line);
    while ((c = fgetc(fmn_vdev_trace)) != EOF && c != '\n') { char ch = (char)c; fmn_sb_putn(&fmn_vdev_line, &ch, 1); }
    fmn_sb_putn(&fmn_vdev_line, "", 1);
    if (fmn_vdev_line.n > 1) { fmn_vdev_line_ms = strtod(fmn_vdev_line.p, NULL); return fmn_vdev_line_ms; }
    if (c == EOF) {
      const char *t = getenv("FMN_DOM_TRACE");
      fclose(fmn_vdev_trace); fmn_vdev_trace = NULL; fmn_vdev_trace_state = 2;
      free(fmn_vdev_line.p); fmn_vdev_line.p = NULL;
      if (t != NULL && t[0] == '1') fprintf(stderr, "dom events: %ld replayed, %ld skipped\n", fmn_vdev_ran, fmn_vdev_skipped);
    }
  }
  return -1;
}
/* runs the next line of the trace (fmn_browser_replay_at said there is one) */
static FMN_UNUSED void fmn_browser_replay_one(void) {
  char *k = strchr(fmn_vdev_line.p, '\t'), *a, *b;
  int ok = 0;
  double ms = fmn_vdev_line_ms;
  fmn_vdev_line_ms = -1;
  if (k == NULL) { fmn_vdev_skipped++; return; }
  k++;
  a = k[0] != 0 && k[1] == '\t' ? k + 2 : k + 1;
  switch (k[0]) {
  case 'E': ok = fmn_vdev_replay_one(a); break;
  case 'G':
    b = strchr(a, '\t');
    if (b != NULL && b[1] != 0 && b[2] == '\t' && fmn_vdev_global_fn != NULL) { *b = 0; ok = fmn_vdev_global_fn(a, b[1], b + 3); }
    break;
  case 'F': ok = fmn_vdev_frame_fn != NULL && fmn_vdev_frame_fn(ms); break;
  case 'D': ok = a[0] != 0 && a[1] == '\t' && fmn_vdev_dom_fn != NULL && fmn_vdev_dom_fn(a[0] == '1', a + 2); break;
  case 'U': if (fmn_browser_url_change_fn != NULL) { fmn_browser_url_change_fn(); ok = 1; } break;
  case 'R': if (fmn_browser_url_request_fn != NULL) { fmn_browser_url_request_fn(fmn_str_new(a, (int64_t)strlen(a))); ok = 1; } break;
  default: break;
  }
  if (ok) fmn_vdev_ran++; else fmn_vdev_skipped++;
}
/* a program without effects: every line after init */
static FMN_UNUSED void fmn_browser_replay(void) {
  while (fmn_browser_replay_at() >= 0) fmn_browser_replay_one();
}
#else
static FMN_UNUSED void fmn_browser_replay(void) { }
static FMN_UNUSED double fmn_browser_replay_at(void) { return -1; }
static FMN_UNUSED void fmn_browser_replay_one(void) { }
#endif

#ifdef FMN_WASM_REACTOR
double fmn_wasm_next(void);
/* the shim's listener (DOM-c): see the header comment; json is copied out before anything can grow the memory */
__attribute__((export_name("fmn_wasm_event_decode"))) int fmn_wasm_event_decode(uint32_t hid, const char *json, size_t n) {
  return fmn_vdev_decode(hid, json, n);
}
/* the misses of the last decode: [[path..., key or null], ...] (NUL terminated, valid until the next decode) */
__attribute__((export_name("fmn_wasm_event_misses"))) const char *fmn_wasm_event_misses(void) {
  if (fmn_vdev_miss.p == NULL || fmn_vdev_nmiss == 0) return "[]";
  fmn_sb_putn(&fmn_vdev_miss, "", 1);
  fmn_vdev_miss.n--;
  return fmn_vdev_miss.p;
}
__attribute__((export_name("fmn_wasm_event_send"))) double fmn_wasm_event_send(uint32_t ticket, const uint32_t *chains, size_t nc, int sync) {
  if (!fmn_wasm_enter("fmn_wasm_event_send: the program is not running")) return -2;     /* R2 #5 */
  fmn_vdev_send(ticket, chains, nc, sync);
  fmn_wasm_leave();
  fflush(stdout);
  return fmn_wasm_next();
}
/* FIX-r2c: a decoded message whose send will not come (the listener's eventNode chain does not reach the root) */
__attribute__((export_name("fmn_wasm_event_drop"))) void fmn_wasm_event_drop(uint32_t ticket) { if (fmn_wasm_running()) fmn_vdev_wait_drop(ticket); }
__attribute__((export_name("fmn_wasm_event_release"))) void fmn_wasm_event_release(uint32_t id) { if (fmn_wasm_running()) fmn_vdev_release(id); }
#endif
