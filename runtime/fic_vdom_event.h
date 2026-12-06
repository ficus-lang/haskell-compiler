/* DOM-c (docs/DOM-DESIGN.md section 7): the events of a browser program. Emitted after runtime/fic_vdom_diff.h into browser programs,
   whose generated C defines fic_browser_send (Elm's sendToApp: the message as a word, into fic_app_step).

   Ids. The patch buffer names a handler (an EVENT fact, with its mapAttribute facts) and a chain of taggers (the functions of nested
   Html.map nodes, outermost first) by an id. The table keeps what an id names alive until the shim releases the id: when it replaces a
   listener's handler or a tagger, or when the listener or the eventNode object that holds it is collected (FinalizationRegistry), as
   Elm's listeners and eventNode objects keep their handler and taggers. fic_browser_stop releases the rest. Natively no shim reads the
   buffer: every frame's ids are released after it.

   Events. The shim calls fic_wasm_event_decode(handler id, JSON) with a snapshot of the event: an object of the host is a "partial"
   object, the JSON object whose key "\u0000" holds [path, own, all] (the path from the event to it; once asked for, the lists of
   its own enumerable keys and of every enumerable key, else null) and the fields read so far; a field the host object lacks is
   the "absent" object {"\u0000": null}. fic_vdev_run is Json.Decode's interpreter (runtime/fic_json.h fic_jd_run)
   that records a miss where a decoder reads past the snapshot: a field not in a partial object, or the keys of one (keyValuePairs,
   dict, keys, value). With misses the result is dropped and the shim extends the snapshot and calls again (a decoder is pure). Then:
   the Handler's value gives the message, stopPropagation and preventDefault as in _VirtualDom_makeCallback (through the Elm
   functions of the EVH, overlay/FicOverlayBrowser.elm), the mapAttribute functions apply innermost first, and the message waits.
   The shim calls stopPropagation and preventDefault, then fic_wasm_event_send with the tagger chain ids of the listener's eventNode
   chain (innermost first): each chain applies innermost first, then fic_browser_send, with isSync = stopPropagation.
   FIX-r2c (R2 #1): each decoded message waits under its own ticket (the decode's result is ticket << 3 | flags), and the send names
   it: the shim may hold several sends while WASM-yield work is queued, and each must deliver its own event's message. */

#define FIC_VDEV_FACT 1
#define FIC_VDEV_CHAIN 2

static void fic_browser_send(fic_word w);                /* the generated C: sendToApp (the message word consumed) */

typedef struct fic_vdev_chain { int n; fic_ref *f; char *cin, *cout; } fic_vdev_chain;
typedef struct fic_vdev_slot { int kind; void *obj; uint32_t next; } fic_vdev_slot;
static fic_vdev_slot *fic_vdev_tab;                       /* slot i is id i + 1 */
static uint32_t fic_vdev_cap, fic_vdev_len, fic_vdev_free, fic_vdev_live;    /* free: a list of free slots through next (id, 0 none) */

static uint32_t fic_vdev_new(int kind, void *obj) {
  uint32_t id;
  if (fic_vdev_free != 0) { id = fic_vdev_free; fic_vdev_free = fic_vdev_tab[id - 1].next; }
  else {
    if (fic_vdev_len == fic_vdev_cap) {
      fic_vdev_cap = fic_vdev_cap ? 2 * fic_vdev_cap : 256;
      fic_vdev_tab = (fic_vdev_slot *)realloc(fic_vdev_tab, (size_t)fic_vdev_cap * sizeof(fic_vdev_slot));
      if (fic_vdev_tab == NULL) abort();
    }
    id = ++fic_vdev_len;
  }
  fic_vdev_tab[id - 1].kind = kind; fic_vdev_tab[id - 1].obj = obj; fic_vdev_tab[id - 1].next = 0;
  fic_vdev_live++;
  return id;
}
static void *fic_vdev_get(uint32_t id, int kind) {
  if (id == 0 || id > fic_vdev_len || fic_vdev_tab[id - 1].kind != kind) return NULL;
  return fic_vdev_tab[id - 1].obj;
}
static FIC_UNUSED void fic_vdev_release(uint32_t id) {
  fic_vdev_slot *s;
  if (id == 0 || id > fic_vdev_len || fic_vdev_tab[id - 1].kind == 0) return;
  s = &fic_vdev_tab[id - 1];
  if (s->kind == FIC_VDEV_FACT) FIC_RC_DROP((fic_ref)s->obj);
  else {
    fic_vdev_chain *c = (fic_vdev_chain *)s->obj;
    int i;
    for (i = 0; i < c->n; i++) FIC_RC_DROP(c->f[i]);
    free(c->f); free(c->cin); free(c->cout); free(c);
  }
  s->kind = 0; s->obj = NULL; s->next = fic_vdev_free; fic_vdev_free = id;
  fic_vdev_live--;
}
static uint32_t fic_vdev_fact_id(fic_ref fact) { FIC_RC_DUP(fact); return fic_vdev_new(FIC_VDEV_FACT, fact); }
/* the functions of the nested TAGGER nodes from t down, outermost first (Elm's tagger array) */
static uint32_t fic_vdev_chain_id(fic_ref t) {
  fic_vdev_chain *c = (fic_vdev_chain *)fic_vdb_xalloc(sizeof(fic_vdev_chain));
  fic_ref u;
  int n = 0, i;
  for (u = t; u->tag == FIC_TAG_VD_TAGGER; u = ((fic_vdom_tagger *)u)->node) n++;
  c->n = n;
  c->f = (fic_ref *)fic_vdb_xalloc((size_t)n * sizeof(fic_ref));
  c->cin = (char *)fic_vdb_xalloc((size_t)n); c->cout = (char *)fic_vdb_xalloc((size_t)n);
  for (u = t, i = 0; i < n; u = ((fic_vdom_tagger *)u)->node, i++) {
    fic_vdom_tagger *g = (fic_vdom_tagger *)u;
    FIC_RC_DUP(g->tagger);
    c->f[i] = g->tagger; c->cin[i] = g->cin; c->cout[i] = g->cout;
  }
  return fic_vdev_new(FIC_VDEV_CHAIN, c);
}
static void fic_vdev_frame_done(void) {                  /* natively: nobody holds an id */
  uint32_t id;
  for (id = 1; id <= fic_vdev_len; id++) fic_vdev_release(id);
}

/* ---- _VirtualDom_equalEvents: the same Handler constructor and decoders equal by elm/json's _Json_equality (functions and the
        constants of succeed and null by ===); a mapped event: the same function (Elm compares its map decoder) ---- */
static int fic_vdev_word_same(char code, fic_word a, fic_word b) {
  switch (code) {
  case 'p': return fic_vdb_same(a.p, b.p);
  case 'd': return a.d == b.d;
  case 'i': return a.i == b.i;
  case 'c': return a.c == b.c;
  default: return a.b == b.b;
  }
}
static int fic_vdev_jd_same(fic_ref x, fic_ref y) {
  fic_jdec *a = FIC_JDEC(x), *b = FIC_JDEC(y);
  if (x == y) return 1;
  if (a->kind != b->kind) return 0;
  switch (a->kind) {
  case FIC_JD_NULL: case FIC_JD_SUCCEED:
    if (a->code != b->code) return 0;
    return a->code == 'p' ? fic_vdb_same(a->a, b->a) : fic_vdev_word_same(a->code, a->w, b->w);
  case FIC_JD_FAIL: return fic_vdb_streq(a->a, b->a);
  case FIC_JD_LIST: case FIC_JD_ARRAY: case FIC_JD_VALUES: return fic_vdev_jd_same(a->a, b->a);
  case FIC_JD_FIELD: return fic_vdb_streq(a->a, b->a) && fic_vdev_jd_same(a->b, b->b);
  case FIC_JD_INDEX: return a->n == b->n && fic_vdev_jd_same(a->a, b->a);
  case FIC_JD_ONEOF: {
    fic_ref p = a->a, q = b->a;
    for (; p->tag != 0u && q->tag != 0u; p = ((fic_us_cell *)p)->f1, q = ((fic_us_cell *)q)->f1)
      if (!fic_vdev_jd_same(((fic_us_cell *)p)->f0, ((fic_us_cell *)q)->f0)) return 0;
    return p->tag == 0u && q->tag == 0u; }
  case FIC_JD_MAP1: case FIC_JD_ANDTHEN: return fic_vdb_same(a->a, b->a) && fic_vdev_jd_same(a->b, b->b);
  case FIC_JD_MAP2: return fic_vdb_same(a->a, b->a) && fic_vdev_jd_same(a->b, b->b) && fic_vdev_jd_same(a->c, b->c);
  default: return 0;                                     /* the primitives are one static object each: x == y above */
  }
}
static int fic_vdev_event_same(fic_ref x, fic_ref y) {
  fic_ref hx, hy;
  if (x == y) return 1;
  if (x->nptr != y->nptr) return 0;
  if (x->nptr == 3) return fic_vdb_same(FIC_VD_FACT(x)->tagger, FIC_VD_FACT(y)->tagger) && fic_vdev_event_same(FIC_VD_FACT(x)->value, FIC_VD_FACT(y)->value);
  hx = fic_vdb_handler(x); hy = fic_vdb_handler(y);
  return hx == hy || (hx->tag == hy->tag && fic_vdev_jd_same(((fic_vdom_cell2 *)hx)->f0, ((fic_vdom_cell2 *)hy)->f0));
}

/* ---- the snapshot: partial and absent objects, and the misses ---- */
static fic_sb fic_vdev_miss;          /* the misses as JSON: [[path..., key], ...]; key null: its own keys (as elm/json's keyValuePairs
                                         reads them), true: every enumerable key (Decode.value) */
static int fic_vdev_nmiss;
static int fic_vdev_is_marker(fic_ref k) { return FIC_STR(k)->len == 1 && FIC_STR(k)->data[0] == 0; }
static fic_ref fic_vdev_marker(fic_ref v) {               /* a partial object's [path, own, all], else NULL */
  fic_ref keys;
  int64_t i, n;
  if (v->tag != FIC_TAG_JOBJ) return NULL;
  keys = ((fic_jobj *)v)->keys; n = fic_json_len(keys);
  for (i = 0; i < n; i++)
    if (fic_vdev_is_marker(fic_json_at(keys, i))) {
      fic_ref m = fic_json_at(((fic_jobj *)v)->vals, i);
      return m->tag == FIC_TAG_VEC_REF && fic_json_len(m) == 3 ? m : NULL;
    }
  return NULL;
}
/* the object as Elm sees it through a key list (own or all): those keys in that order (JavaScript's), their values (owned) */
static fic_ref fic_vdev_view(fic_ref obj, fic_ref list) {
  int64_t n = fic_json_len(list), i;
  fic_ref keys = fic_ja_new(n, FIC_TAG_VEC_REF), vals = fic_ja_new(n, FIC_TAG_VEC_REF);
  for (i = 0; i < n; i++) {
    fic_ref k = fic_json_at(list, i);
    int64_t j = fic_json_find_key(((fic_jobj *)obj)->keys, k);
    fic_ref v = j >= 0 ? fic_json_at(((fic_jobj *)obj)->vals, j) : &fic_json_null_obj;
    FIC_RC_DUP(k); FIC_RC_DUP(v);
    fic_ja_data(keys)[i].p = k; fic_ja_data(vals)[i].p = v;
  }
  return fic_json_obj_new(keys, vals);
}
static int fic_vdev_absent(fic_ref v) {
  return v->tag == FIC_TAG_JOBJ && fic_json_len(((fic_jobj *)v)->keys) == 1 && fic_vdev_is_marker(fic_json_at(((fic_jobj *)v)->keys, 0))
         && fic_json_at(((fic_jobj *)v)->vals, 0)->tag == FIC_TAG_JNULL;
}
static void fic_vdev_record(fic_ref path, fic_ref key, int all) {  /* key NULL: the keys (all: every enumerable one) */
  fic_ref t = fic_json_encode(0, path);
  int64_t n = FIC_STR(t)->len;
  fic_sb_puts(&fic_vdev_miss, fic_vdev_nmiss++ ? "," : "[");
  fic_sb_putn(&fic_vdev_miss, FIC_STR(t)->data, n - 1);   /* without its ']' */
  if (n > 2) fic_sb_puts(&fic_vdev_miss, ",");
  if (key == NULL) fic_sb_puts(&fic_vdev_miss, all ? "true" : "null");
  else { fic_ref k = fic_json_encode(0, key); fic_sb_putn(&fic_vdev_miss, FIC_STR(k)->data, FIC_STR(k)->len); FIC_RC_DROP(k); }
  fic_sb_puts(&fic_vdev_miss, "]");
  FIC_RC_DROP(t);
}

/* ---- fic_jd_run with the misses (dec and val borrowed; NULL and *out on success, else an owned Error) ---- */
static fic_ref fic_vdev_run(fic_ref dec, fic_ref val, fic_word *out, char *code);

static fic_ref fic_vdev_run_seq(fic_ref sub, fic_ref arr, fic_ref keys, fic_word *out) {
  int64_t n = fic_json_len(arr), i;
  fic_word *xs = (fic_word *)malloc((size_t)(n + 1) * sizeof(fic_word));
  char ec = 'p';
  fic_ref list;
  if (xs == NULL) abort();
  for (i = 0; i < n; i++) {
    fic_ref err = fic_vdev_run(sub, fic_json_at(arr, i), &xs[i], &ec);
    if (err != NULL) {
      int64_t k;
      if (ec == 'p') for (k = 0; k < i; k++) FIC_RC_DROP(xs[k].p);
      free(xs);
      return keys != NULL ? fic_jd_err_field(fic_json_at(keys, i), err) : fic_jd_err_index(i, err);
    }
  }
  list = fic_nil();
  for (i = n - 1; i >= 0; i--) list = fic_jd_cons(ec, xs[i], list);
  free(xs);
  out->p = list;
  return NULL;
}

static fic_ref fic_vdev_missing_field(fic_jdec *d, fic_ref val) {
  fic_sb b;
  fic_sb_init(&b);
  fic_sb_puts(&b, "Expecting an OBJECT with a field named `");
  fic_sb_putn(&b, FIC_STR(d->a)->data, FIC_STR(d->a)->len);
  fic_sb_puts(&b, "`");
  return fic_jd_failure(fic_sb_str(&b), val);
}

static fic_ref fic_vdev_run(fic_ref dec, fic_ref val, fic_word *out, char *code) {
  fic_jdec *d = FIC_JDEC(dec);
  fic_ref e;
  switch (d->kind) {
  case FIC_JD_KEYS: case FIC_JD_VALUES: {              /* keyValuePairs, dict: the own keys (elm/json's hasOwnProperty) */
    fic_ref m = fic_vdev_marker(val), view;
    out->i = 0; *code = d->code;
    if (m != NULL && fic_json_at(m, 1)->tag != FIC_TAG_VEC_REF) {
      fic_vdev_record(fic_json_at(m, 0), NULL, 0);
      return fic_jd_expecting("the keys of the event's object", val);
    }
    view = m != NULL ? fic_vdev_view(val, fic_json_at(m, 1)) : val;
    if (d->kind == FIC_JD_KEYS) e = fic_jd_run(dec, view, out, code);
    else if (view->tag != FIC_TAG_JOBJ) e = fic_jd_expecting("an OBJECT", view);
    else e = fic_vdev_run_seq(d->a, ((fic_jobj *)view)->vals, ((fic_jobj *)view)->keys, out);
    if (m != NULL) FIC_RC_DROP(view);
    return e; }
  case FIC_JD_VALUE: {                                   /* Decode.value: every enumerable key, one level */
    fic_ref m = fic_vdev_marker(val);
    if (m == NULL) return fic_jd_run(dec, val, out, code);
    *code = d->code;
    if (fic_json_at(m, 2)->tag != FIC_TAG_VEC_REF) { fic_vdev_record(fic_json_at(m, 0), NULL, 1); FIC_RC_DUP(val); out->p = val; return NULL; }
    out->p = fic_vdev_view(val, fic_json_at(m, 2));
    return NULL; }
  case FIC_JD_LIST: case FIC_JD_ARRAY:
    out->i = 0; *code = d->code;
    if (val->tag != FIC_TAG_VEC_REF) return fic_jd_expecting(d->kind == FIC_JD_LIST ? "a LIST" : "an ARRAY", val);
    return fic_vdev_run_seq(d->a, val, NULL, out);
  case FIC_JD_FIELD: {
    int64_t i = val->tag == FIC_TAG_JOBJ ? fic_json_find_key(((fic_jobj *)val)->keys, d->a) : -1;
    fic_ref err;
    out->i = 0; *code = d->code;
    if (val->tag == FIC_TAG_VEC_REF) {                /* L36: an array has the fields "length" and its indices */
      int64_t ix = fic_json_index_key(d->a);
      if (ix >= 0 && ix < fic_json_len(val)) {
        err = fic_vdev_run(d->b, fic_json_at(val, ix), out, code);
        return err == NULL ? NULL : fic_jd_err_field(d->a, err);
      }
      if (FIC_STR(d->a)->len == 6 && memcmp(FIC_STR(d->a)->data, "length", 6) == 0) {
        fic_ref len = fic_json_int(fic_json_len(val));
        err = fic_vdev_run(d->b, len, out, code);
        FIC_RC_DROP(len);
        return err == NULL ? NULL : fic_jd_err_field(d->a, err);
      }
    }
    if (i < 0) {
      fic_ref m = fic_vdev_marker(val);
      if (m != NULL) fic_vdev_record(fic_json_at(m, 0), d->a, 0);
      return fic_vdev_missing_field(d, val);
    }
    if (fic_vdev_absent(fic_json_at(((fic_jobj *)val)->vals, i))) return fic_vdev_missing_field(d, val);
    err = fic_vdev_run(d->b, fic_json_at(((fic_jobj *)val)->vals, i), out, code);
    return err == NULL ? NULL : fic_jd_err_field(d->a, err); }
  case FIC_JD_INDEX: {
    fic_ref err;
    out->i = 0; *code = d->code;
    if (val->tag != FIC_TAG_VEC_REF || d->n < 0 || d->n >= fic_json_len(val)) return fic_jd_run(dec, val, out, code);    /* its failure */
    err = fic_vdev_run(d->a, fic_json_at(val, d->n), out, code);
    return err == NULL ? NULL : fic_jd_err_index(d->n, err); }
  case FIC_JD_ONEOF: {
    fic_ref p, list, *errs = NULL;
    int64_t n = 0, cap = 0, i;
    for (p = d->a; p->tag != 0u; p = ((fic_us_cell *)p)->f1) {
      fic_ref err = fic_vdev_run(((fic_us_cell *)p)->f0, val, out, code);
      if (err == NULL) { fic_json_drop_all(errs, n); free(errs); return NULL; }
      if (n == cap) { cap = cap == 0 ? 4 : cap * 2; errs = (fic_ref *)realloc(errs, (size_t)cap * sizeof(fic_ref)); if (errs == NULL) abort(); }
      errs[n++] = err;
    }
    list = fic_nil();
    for (i = n - 1; i >= 0; i--) list = fic_us_cons_cell(errs[i], list);
    free(errs);
    out->i = 0; *code = d->code;
    return fic_jd_err_oneof(list); }
  case FIC_JD_MAP1: {
    fic_word x;
    char cx;
    fic_ref err = fic_vdev_run(d->b, val, &x, &cx);
    if (err != NULL) { out->i = 0; *code = d->code; return err; }
    *out = fic_ap1(d->a, cx == 'p' ? 1u : 0u, x);
    *code = d->code;
    return NULL; }
  case FIC_JD_MAP2: {
    fic_word x, y;
    char cx, cy;
    int before = fic_vdev_nmiss;
    fic_ref err = fic_vdev_run(d->b, val, &x, &cx);
    if (err != NULL) {
      if (fic_vdev_nmiss != before) {                     /* the second one's misses too, for the next round */
        fic_ref e2 = fic_vdev_run(d->c, val, &y, &cy);
        if (e2 != NULL) FIC_RC_DROP(e2); else if (cy == 'p') FIC_RC_DROP(y.p);
      }
      out->i = 0; *code = d->code;
      return err;
    }
    err = fic_vdev_run(d->c, val, &y, &cy);
    if (err != NULL) { if (cx == 'p') FIC_RC_DROP(x.p); out->i = 0; *code = d->code; return err; }
    *out = fic_ap2(d->a, (cx == 'p' ? 1u : 0u) | (cy == 'p' ? 2u : 0u), x, y);
    *code = d->code;
    return NULL; }
  case FIC_JD_ANDTHEN: {
    fic_word x;
    char cx;
    fic_ref next, err = fic_vdev_run(d->b, val, &x, &cx);
    if (err != NULL) { out->i = 0; *code = d->code; return err; }
    next = fic_ap1(d->a, cx == 'p' ? 1u : 0u, x).p;
    err = fic_vdev_run(next, val, out, code);
    FIC_RC_DROP(next);
    return err; }
  default:                                                /* the primitives, null, succeed, fail: as Json.Decode */
    return fic_jd_run(dec, val, out, code);
  }
}

/* ---- decode and send ---- */
/* FIX-r2c (R2 #1): the decoded messages waiting for their sends, oldest first, each under a ticket (1 .. 2^27 - 1, wrapping) */
typedef struct fic_vdev_wait { fic_word msg; uint32_t ticket; char code; } fic_vdev_wait;
static fic_vdev_wait *fic_vdev_waits;
static size_t fic_vdev_nwait, fic_vdev_capwait;
static uint32_t fic_vdev_next_ticket;
#define FIC_VDEV_TICKETS 0x7FFFFFFu

static FIC_UNUSED uint32_t fic_vdev_wait_add(fic_word msg, char code) {
  if (fic_vdev_nwait == fic_vdev_capwait) {
    fic_vdev_capwait = fic_vdev_capwait ? 2 * fic_vdev_capwait : 8;
    fic_vdev_waits = (fic_vdev_wait *)realloc(fic_vdev_waits, fic_vdev_capwait * sizeof(fic_vdev_wait));
    if (fic_vdev_waits == NULL) abort();
  }
  fic_vdev_next_ticket = fic_vdev_next_ticket >= FIC_VDEV_TICKETS ? 1 : fic_vdev_next_ticket + 1;
  fic_vdev_waits[fic_vdev_nwait].msg = msg;
  fic_vdev_waits[fic_vdev_nwait].code = code;
  fic_vdev_waits[fic_vdev_nwait].ticket = fic_vdev_next_ticket;
  fic_vdev_nwait++;
  return fic_vdev_next_ticket;
}
/* takes the message of `ticket` out of the table: 0 when no message waits under it */
static FIC_UNUSED int fic_vdev_wait_take(uint32_t ticket, fic_word *msg, char *code) {
  size_t i;
  for (i = 0; i < fic_vdev_nwait; i++)
    if (fic_vdev_waits[i].ticket == ticket) {
      *msg = fic_vdev_waits[i].msg; *code = fic_vdev_waits[i].code;
      memmove(fic_vdev_waits + i, fic_vdev_waits + i + 1, (fic_vdev_nwait - i - 1) * sizeof(fic_vdev_wait));
      fic_vdev_nwait--;
      return 1;
    }
  return 0;
}
/* the message of `ticket` dropped unsent (Elm: a listener whose eventNode chain does not reach the root loses it) */
static FIC_UNUSED void fic_vdev_wait_drop(uint32_t ticket) {
  fic_word msg;
  char code;
  if (fic_vdev_wait_take(ticket, &msg, &code) && code == 'p') FIC_RC_DROP(msg.p);
}
static void fic_vdev_drop_msg(void) {                     /* every waiting message (stop) */
  size_t i;
  for (i = 0; i < fic_vdev_nwait; i++) if (fic_vdev_waits[i].code == 'p') FIC_RC_DROP(fic_vdev_waits[i].msg.p);
  free(fic_vdev_waits); fic_vdev_waits = NULL;
  fic_vdev_nwait = fic_vdev_capwait = 0;
}
static fic_word fic_vdev_dup(fic_word w, char code) { if (code == 'p') FIC_RC_DUP(w.p); return w; }
#define FIC_VDEV_MASK(c) ((c) == 'p' ? 1u : 0u)

/* the handler `hid` on the event (Json text of n bytes): -1 misses (fic_vdev_misses), 0 nothing to do (an unknown handler, a failed
   decoder), else ticket << 3 | 1 | 2 stopPropagation | 4 preventDefault, and the message waits for fic_vdev_send of that ticket */
static FIC_UNUSED int fic_vdev_decode(uint32_t hid, const char *json, size_t n) {
  fic_ref fact = (fic_ref)fic_vdev_get(hid, FIC_VDEV_FACT), inner, h, text, ev, err, maps[64];
  fic_vdom_evh *evh;
  fic_word v, msg;
  char code, cmsg;
  int kind, nm = 0, i, stop = 0, prevent = 0;
  uint32_t ticket;
  free(fic_vdev_miss.p); fic_sb_init(&fic_vdev_miss); fic_vdev_nmiss = 0;
  if (fact == NULL) return 0;
  for (inner = fact; inner->nptr == 3; inner = FIC_VD_FACT(inner)->value) if (nm < 64) maps[nm++] = inner;
  if (nm >= 64) return 0;
  h = FIC_VD_FACT(inner)->value;
  if (h->tag != FIC_TAG_VD_EVH) return 0;                 /* the kernel's `on` (no overlay): no reader of its value */
  evh = (fic_vdom_evh *)h;
  kind = (int)evh->handler->tag;
  text = fic_str_new(json, (int64_t)n);
  ev = fic_json_parse(text);
  FIC_RC_DROP(text);
  if (ev == NULL) return 0;
  err = fic_vdev_run(((fic_vdom_cell2 *)evh->handler)->f0, ev, &v, &code);
  FIC_RC_DROP(ev);
  if (fic_vdev_nmiss != 0) {
    if (err != NULL) FIC_RC_DROP(err); else if (code == 'p') FIC_RC_DROP(v.p);
    fic_sb_puts(&fic_vdev_miss, "]");
    return -1;
  }
  if (err != NULL) { FIC_RC_DROP(err); return 0; }
  cmsg = evh->cmsg;
  switch (kind) {                                         /* 0 Normal, 1 MayStopPropagation, 2 MayPreventDefault, 3 Custom */
  case 0: msg = v; break;
  case 1: case 2: {
    fic_word b;
    msg = fic_ap1(evh->first, 1u, fic_vdev_dup(v, 'p'));
    b = fic_ap1(evh->second, 1u, v);
    if (kind == 1) stop = b.b != 0; else prevent = b.b != 0;
    break; }
  default:
    msg = fic_ap1(evh->message, 1u, fic_vdev_dup(v, 'p'));
    stop = fic_ap1(evh->stop, 1u, fic_vdev_dup(v, 'p')).b != 0;
    prevent = fic_ap1(evh->prevent, 1u, v).b != 0;
    break;
  }
  for (i = nm - 1; i >= 0; i--) {                         /* mapAttribute: the innermost function first */
    fic_vdom_fact *m = FIC_VD_FACT(maps[i]);
    msg = fic_ap1(m->tagger, FIC_VDEV_MASK(m->cin), msg);
    cmsg = m->cout;
  }
  ticket = fic_vdev_wait_add(msg, cmsg);
  return (int)(ticket << 3) | 1 | (stop ? 2 : 0) | (prevent ? 4 : 0);
}

/* the message waiting under `ticket` (a decode's result >> 3) through the tagger chains (ids, innermost eventNode first), then
   sendToApp; sync: Elm's isSync. An unknown ticket (dropped by stop) sends nothing. */
static FIC_UNUSED void fic_vdev_send(uint32_t ticket, const uint32_t *chains, size_t nc, int sync) {
  fic_word msg;
  char code;
  size_t k;
  if (!fic_vdev_wait_take(ticket, &msg, &code)) return;
  for (k = 0; k < nc; k++) {
    fic_vdev_chain *c = (fic_vdev_chain *)fic_vdev_get(chains[k], FIC_VDEV_CHAIN);
    int i;
    if (c == NULL) {                                      /* released: Elm would still hold it; the message is dropped */
      if (code == 'p') FIC_RC_DROP(msg.p);
      return;
    }
    for (i = c->n - 1; i >= 0; i--) msg = fic_ap1(c->f[i], FIC_VDEV_MASK(c->cin[i]), msg);
    if (c->n > 0) code = c->cout[0];
  }
  fic_browser_sync = sync;
  fic_browser_send(msg);
  fic_browser_sync = 0;
}

static void fic_vdev_stop(void) {
  uint32_t id;
  fic_vdev_drop_msg();
  for (id = 1; id <= fic_vdev_len; id++) fic_vdev_release(id);
  free(fic_vdev_tab); fic_vdev_tab = NULL;
  fic_vdev_cap = fic_vdev_len = fic_vdev_free = 0;
  free(fic_vdev_miss.p); fic_vdev_miss.p = NULL; fic_vdev_miss.n = fic_vdev_miss.cap = 0; fic_vdev_nmiss = 0;
}

#ifndef FIC_WASM_REACTOR
/* ---- natively (tests): FIC_DOM_EVENTS=file replays the listener calls of a WASM run (ficus-tools/dom/drive.mjs with
        FIC_EVENT_TRACE): a line "type<TAB>path<TAB>json", path the child positions of the listener's node (comma separated, "" the
        root), json the event's last snapshot. The node is found in the node drawn last (taggers and thunks are their node's DOM
        node; the taggers on the way are the listener's eventNode chain), then the handler of that type decodes and sends. Natively
        every update draws at once, so the node drawn last may not be the one the WASM run had: a missing node or handler, or a
        snapshot without what the decoder reads, skips the line. Run by the empty event loop of a program without effects. ---- */
static int fic_vdev_replay_one(char *line) {
  char *path = strchr(line, '\t'), *json, *p;
  fic_ref n = fic_browser_curr, facts, ev = NULL, cat = fic_vdom_sstr_ref(1 + FIC_VD_EVENT);
  uint32_t chains[64], hid;
  size_t nc = 0, k;
  int64_t i, m;
  int r;
  if (path == NULL || n == NULL) { FIC_RC_DROP(cat); return 0; }
  *path++ = 0;
  json = strchr(path, '\t');
  if (json == NULL) { FIC_RC_DROP(cat); return 0; }
  *json++ = 0;
  for (p = path;;) {
    while (n->tag == FIC_TAG_VD_TAGGER || n->tag == FIC_TAG_VD_THUNK) {
      if (n->tag == FIC_TAG_VD_THUNK) { n = fic_vdom_force(n); continue; }
      if (nc < 64) chains[nc++] = fic_vdev_chain_id(n);
      while (n->tag == FIC_TAG_VD_TAGGER) n = ((fic_vdom_tagger *)n)->node;
    }
    if (*p == 0) break;
    if (n->tag != FIC_TAG_VD_NODE && n->tag != FIC_TAG_VD_KEYED) { FIC_RC_DROP(cat); return 0; }
    i = strtoll(p, &p, 10);
    if (i < 0 || i >= fic_ja_length(FIC_VD_NODE(n)->kids)) { FIC_RC_DROP(cat); return 0; }
    n = fic_ja_data(FIC_VD_NODE(n)->kids)[i].p;
    if (*p == ',') p++;
  }
  if (n->tag != FIC_TAG_VD_NODE && n->tag != FIC_TAG_VD_KEYED) { FIC_RC_DROP(cat); return 0; }
  facts = FIC_VD_NODE(n)->facts;
  m = fic_ja_length(((fic_vdom_facts *)facts)->keys);
  for (i = 0; i < m; i++)
    if (fic_vdb_streq(fic_ja_data(((fic_vdom_facts *)facts)->keys)[i].p, cat)) {
      fic_ref map = fic_ja_data(((fic_vdom_facts *)facts)->vals)[i].p, t = fic_str_new(line, (int64_t)strlen(line));
      int64_t j = fic_vdb_find(FIC_VD_MAPO(map)->keys, t);
      FIC_RC_DROP(t);
      if (j >= 0) ev = fic_ja_data(FIC_VD_MAPO(map)->vals)[j].p;
    }
  FIC_RC_DROP(cat);
  if (ev == NULL) return 0;
  hid = fic_vdev_fact_id(ev);
  r = fic_vdev_decode(hid, json, strlen(json));
  if (r < 0) return 0;
  for (k = 0; k < nc / 2; k++) { uint32_t t = chains[k]; chains[k] = chains[nc - 1 - k]; chains[nc - 1 - k] = t; }   /* innermost first */
  if (r > 0) fic_vdev_send((uint32_t)r >> 3, chains, nc, (r & 2) != 0);
  return 1;
}
/* DOM-d: the trace has a time and a kind per line: "ms<TAB>E<TAB>type<TAB>path<TAB>json" (a listener of the view, as above),
   "ms G type target json" (a Browser.Events listener: target d or w), "ms F" (an animation frame), "ms U" (popstate: onUrlChange),
   "ms R href" (a link the application diverted), "ms D ok text" (the answer to the oldest Browser.Dom call). A program with effects runs each line in its event loop before the first timer due
   after it (runtime/fic_sched.h, patched by Ficus.Mono.BrowserFx.patchReplay; FIC_TIME's virtual clock is the trace's time); one
   without runs them all after init. G and F go to runtime/fic_browser.h through these hooks (set when it has a listener or a request). */
static int (*fic_vdev_global_fn)(const char *type, char target, const char *json);
static int (*fic_vdev_frame_fn)(double ms);
static int (*fic_vdev_dom_fn)(int ok, const char *text);
static FILE *fic_vdev_trace;
static int fic_vdev_trace_state;                          /* 0 not opened, 1 reading, 2 done */
static fic_sb fic_vdev_line;                              /* the next line (NUL terminated), when fic_vdev_line_ms >= 0 */
static double fic_vdev_line_ms = -1;
static long fic_vdev_ran, fic_vdev_skipped;

/* the time of the next line of the trace, or -1 when there is none (the report is printed then) */
static FIC_UNUSED double fic_browser_replay_at(void) {
  int c;
  if (fic_vdev_line_ms >= 0) return fic_vdev_line_ms;
  if (fic_vdev_trace_state == 0) {
    const char *f = getenv("FIC_DOM_EVENTS");
    fic_vdev_trace = f != NULL ? fopen(f, "r") : NULL;
    fic_vdev_trace_state = fic_vdev_trace != NULL ? 1 : 2;
  }
  while (fic_vdev_trace_state == 1) {
    free(fic_vdev_line.p);
    fic_sb_init(&fic_vdev_line);
    while ((c = fgetc(fic_vdev_trace)) != EOF && c != '\n') { char ch = (char)c; fic_sb_putn(&fic_vdev_line, &ch, 1); }
    fic_sb_putn(&fic_vdev_line, "", 1);
    if (fic_vdev_line.n > 1) { fic_vdev_line_ms = strtod(fic_vdev_line.p, NULL); return fic_vdev_line_ms; }
    if (c == EOF) {
      const char *t = getenv("FIC_DOM_TRACE");
      fclose(fic_vdev_trace); fic_vdev_trace = NULL; fic_vdev_trace_state = 2;
      free(fic_vdev_line.p); fic_vdev_line.p = NULL;
      if (t != NULL && t[0] == '1') fprintf(stderr, "dom events: %ld replayed, %ld skipped\n", fic_vdev_ran, fic_vdev_skipped);
    }
  }
  return -1;
}
/* runs the next line of the trace (fic_browser_replay_at said there is one) */
static FIC_UNUSED void fic_browser_replay_one(void) {
  char *k = strchr(fic_vdev_line.p, '\t'), *a, *b;
  int ok = 0;
  double ms = fic_vdev_line_ms;
  fic_vdev_line_ms = -1;
  if (k == NULL) { fic_vdev_skipped++; return; }
  k++;
  a = k[0] != 0 && k[1] == '\t' ? k + 2 : k + 1;
  switch (k[0]) {
  case 'E': ok = fic_vdev_replay_one(a); break;
  case 'G':
    b = strchr(a, '\t');
    if (b != NULL && b[1] != 0 && b[2] == '\t' && fic_vdev_global_fn != NULL) { *b = 0; ok = fic_vdev_global_fn(a, b[1], b + 3); }
    break;
  case 'F': ok = fic_vdev_frame_fn != NULL && fic_vdev_frame_fn(ms); break;
  case 'D': ok = a[0] != 0 && a[1] == '\t' && fic_vdev_dom_fn != NULL && fic_vdev_dom_fn(a[0] == '1', a + 2); break;
  case 'U': if (fic_browser_url_change_fn != NULL) { fic_browser_url_change_fn(); ok = 1; } break;
  case 'R': if (fic_browser_url_request_fn != NULL) { fic_browser_url_request_fn(fic_str_new(a, (int64_t)strlen(a))); ok = 1; } break;
  default: break;
  }
  if (ok) fic_vdev_ran++; else fic_vdev_skipped++;
}
/* a program without effects: every line after init */
static FIC_UNUSED void fic_browser_replay(void) {
  while (fic_browser_replay_at() >= 0) fic_browser_replay_one();
}
#else
static FIC_UNUSED void fic_browser_replay(void) { }
static FIC_UNUSED double fic_browser_replay_at(void) { return -1; }
static FIC_UNUSED void fic_browser_replay_one(void) { }
#endif

#ifdef FIC_WASM_REACTOR
double fic_wasm_next(void);
/* the shim's listener (DOM-c): see the header comment; json is copied out before anything can grow the memory */
__attribute__((export_name("fic_wasm_event_decode"))) int fic_wasm_event_decode(uint32_t hid, const char *json, size_t n) {
  return fic_vdev_decode(hid, json, n);
}
/* the misses of the last decode: [[path..., key or null], ...] (NUL terminated, valid until the next decode) */
__attribute__((export_name("fic_wasm_event_misses"))) const char *fic_wasm_event_misses(void) {
  if (fic_vdev_miss.p == NULL || fic_vdev_nmiss == 0) return "[]";
  fic_sb_putn(&fic_vdev_miss, "", 1);
  fic_vdev_miss.n--;
  return fic_vdev_miss.p;
}
__attribute__((export_name("fic_wasm_event_send"))) double fic_wasm_event_send(uint32_t ticket, const uint32_t *chains, size_t nc, int sync) {
  if (!fic_wasm_enter("fic_wasm_event_send: the program is not running")) return -2;     /* R2 #5 */
  fic_vdev_send(ticket, chains, nc, sync);
  fic_wasm_leave();
  fflush(stdout);
  return fic_wasm_next();
}
/* FIX-r2c: a decoded message whose send will not come (the listener's eventNode chain does not reach the root) */
__attribute__((export_name("fic_wasm_event_drop"))) void fic_wasm_event_drop(uint32_t ticket) { if (fic_wasm_running()) fic_vdev_wait_drop(ticket); }
__attribute__((export_name("fic_wasm_event_release"))) void fic_wasm_event_release(uint32_t id) { if (fic_wasm_running()) fic_vdev_release(id); }
#endif
