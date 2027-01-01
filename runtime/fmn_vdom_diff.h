/* DOM-b (docs/DOM-DESIGN.md section 6): the diff of elm/virtual-dom, the patch buffer, and the frames of a browser program.
   Needs runtime/fmn_vdom.h; emitted only into browser programs (Browser.sandbox, Browser.element), whose generated C defines
   fmn_browser_view (the view of the model slot) and calls fmn_browser_start, fmn_browser_step and fmn_browser_stop.

   Diff. A port of _VirtualDom_diffHelp, diffNodes, diffFacts, diffKids, diffKeyedKids, insertNode and removeNode (elm/virtual-dom
   1.0.5 = 1.0.6 here): the same patch kinds, pushed in the same order, with the same keyed entries. Elm addresses a patch by the
   index of the old node in a depth first count (descendantsCount) and finds the DOM node by walking the old tree before applying
   anything (_VirtualDom_addDomNodes); here every patch carries the path of child positions to that node instead (the same walk:
   childNodes[j] at each level, a tagger and a thunk are the DOM node of their node), and the shim resolves all paths before it
   applies a patch. A thunk's sub-patches carry absolute paths too.
   Equality as Elm's ===: strings by content, Json numbers by value, other objects by pointer; a closure without captures equals
   another of the same code (Elm's functions are one object each). Html.Lazy (decision rev 294): the function and each argument
   by that rule, a record argument (a box) field by field with that rule per reference field and its scalar bytes. The thunk cache
   moves to the new thunk (y.__node = x.__node).

   Buffer (one per frame, little endian 32 bit words, then the string bytes; a string is (offset, length) into the bytes):
     header  [magic 0x31424446 "FDB1", nwords]  then  [nentries, entry..., npatches, patch...]
     entry   [tag (0 INSERT, 1 MOVE, 2 REMOVE), hasIndex, index, (INSERT: vnode)]
     patch   [kind, plen, path..., edepth] then by kind (edepth, DOM-c: 0 when the patch's eventNode is the program's own, else
             k + 1 when it is the elm_event_node_ref of the node at the first k steps of path, the innermost tagger above it, as
             _VirtualDom_addDomNodesHelp threads it):
       0 REDRAW vnode | 1 FACTS facts | 2 TEXT str | 3 THUNK [n, patch...] | 4 TAGGER [chain id] | 5 REMOVE_LAST [length, diff]
       6 APPEND [length, n, vnode...] | 7 REMOVE [hasData, (entry, n, patch...)]
       8 REORDER [n, patch..., ninserts, (index, entry)..., hasEnd, nend, entry...] | 9 CUSTOM (never built)
     vnode   [0, str] text | [1, tag, ns, facts, nkids, vnode...] element ("" ns: none) | [2, chain id, vnode] the nested taggers
             (Elm's render collapses them; vnode is the first node below them that is not a tagger); a thunk is its node (forced)
     facts   [n, item...] in Elm's object order (a category's entries where the category is):
       [0, key, h, id] event, h the Handler's constructor (0 Normal .. 3 Custom) and id its handler id; [0, key, 255] removed
       [1, key, str] style | [2, key, vt, ...] property: vt 0 str, 1 number (two words, a double), 2 bool w, 3 null, 4 JSON str
       [3, key, has, (str)] attribute (has 0: removed) | [4, key, ns, has, (str)] namespaced attribute
   Frames: fmn_browser_start draws once (Elm's makeAnimator draws at init); on WASM a step tells the shim at once, as Elm's stepper
   runs (the import dom_step: 1 a frame wish, 2 a synchronous draw happened; DOM-d: so the animator's requestAnimationFrame comes
   before those of the step's commands, as in Elm), and the shim's requestAnimationFrame callback calls fmn_wasm_frame (Elm's state
   machine is in the shim); natively every step draws at once (FMN_DOM_TRACE=1 prints a line per frame on stderr).
   DOM-d (docs/DOM-DESIGN.md section 8): Browser.document and Browser.application. The generated C gives the program's kind
   (fmn_browser_kind_of: 0 sandbox or element, 1 document, 2 application; the shim takes over document.body for 1 and 2), sets the
   view's title (fmn_browser_set_title), which goes to the host after the frame's patches when it changed, and for an application
   the two URL functions (Elm's key() and the divertHrefToApp listener's send). The page's location is the host's (natively
   FMN_LOCATION, else http://localhost/, changed by pushUrl and replaceUrl).
   DOM-c (runtime/fmn_vdom_event.h, emitted after this file): handler ids and chain ids name objects that the id table keeps alive
   until the shim releases them (as Elm's listeners and eventNode objects keep their handler and taggers); events equal by Elm's
   _VirtualDom_equalEvents (decoders by _Json_equality) keep the listener and its old handler. */

static uint32_t fmn_vdev_fact_id(fmn_ref fact);
static uint32_t fmn_vdev_chain_id(fmn_ref tagger);
static int fmn_vdev_event_same(fmn_ref x, fmn_ref y);
static void fmn_vdev_frame_done(void);
static void fmn_vdev_stop(void);

#define FMN_VDP_REDRAW 0
#define FMN_VDP_FACTS 1
#define FMN_VDP_TEXT 2
#define FMN_VDP_THUNK 3
#define FMN_VDP_TAGGER 4
#define FMN_VDP_REMOVE_LAST 5
#define FMN_VDP_APPEND 6
#define FMN_VDP_REMOVE 7
#define FMN_VDP_REORDER 8
#define FMN_VDE_INSERT 0
#define FMN_VDE_MOVE 1
#define FMN_VDE_REMOVE 2

/* the counts of the native trace (FMN_DOM_TRACE=1): patches by kind, lazy hits and misses, keyed moves */
static FMN_UNUSED long fmn_vdb_kinds[10], fmn_vdb_lazy_hit, fmn_vdb_lazy_miss, fmn_vdb_moves;
static void *fmn_vdb_xalloc(size_t n) { void *p = calloc(1, n != 0 ? n : 1); if (p == NULL) fmn_oom(); return p; }

/* ---- the patch tree of one frame (malloc'd, freed after encoding); vnodes and strings are borrowed from x and y ---- */
typedef struct fmn_vdpatch fmn_vdpatch;
typedef struct fmn_vdplist { fmn_vdpatch **a; int n, cap; } fmn_vdplist;
typedef struct fmn_vdentry { int tag; fmn_ref vnode; int has_index; int64_t index; int32_t *path; int plen; fmn_vdpatch *data; int id; } fmn_vdentry;
typedef struct fmn_vdins { int64_t index; int has_index; fmn_vdentry *entry; } fmn_vdins;
typedef struct fmn_vdinsl { fmn_vdins *a; int n, cap; } fmn_vdinsl;

/* a facts diff: Elm's diff object, in JS order; an item is a property, a category (sub), or a category's entry */
enum { FMN_VDF_SET, FMN_VDF_REMOVE, FMN_VDF_EMPTY, FMN_VDF_NULL };
typedef struct fmn_vdfitem { fmn_ref key; int op; fmn_ref val; fmn_ref ns; int cat; struct fmn_vdflist *sub; } fmn_vdfitem;
typedef struct fmn_vdflist { fmn_vdfitem *a; int n, cap; int kind; } fmn_vdflist;   /* kind: the category (FMN_VD_*), or -1 the top */

struct fmn_vdpatch {
  int type; int32_t *path; int plen; int tdepth;   /* tdepth: the length of the innermost tagger's path, -1: none (DOM-c) */
  fmn_ref node;                         /* REDRAW: y; TEXT: the string */
  fmn_ref kids; int64_t len, diff;      /* APPEND: y's kids from len; REMOVE_LAST: length, diff */
  fmn_vdflist *facts;                   /* FACTS */
  fmn_vdplist sub;                      /* THUNK; REMOVE with data; REORDER: the local patches */
  int has_data; fmn_vdentry *entry;     /* REMOVE */
  fmn_vdinsl inserts, ends; int has_ends;   /* REORDER */
};

typedef struct fmn_vdframe {
  int32_t *path; int plen, pcap;        /* the path of the node being diffed */
  int tdepth;                           /* DOM-c: the length of the path to the innermost tagger above it, -1 none */
  fmn_vdentry **entries; int nentries, centries;
} fmn_vdframe;

static void fmn_vdb_path_push(fmn_vdframe *f, int32_t i) {
  if (f->plen == f->pcap) { f->pcap = f->pcap ? 2 * f->pcap : 32; f->path = (int32_t *)realloc(f->path, (size_t)f->pcap * sizeof(int32_t)); if (f->path == NULL) fmn_oom(); }
  f->path[f->plen++] = i;
}
static int32_t *fmn_vdb_path_copy(fmn_vdframe *f, int *plen) {
  int32_t *p = (int32_t *)fmn_vdb_xalloc((size_t)f->plen * sizeof(int32_t));
  if (f->plen) memcpy(p, f->path, (size_t)f->plen * sizeof(int32_t));
  *plen = f->plen;
  return p;
}
static fmn_vdpatch *fmn_vdb_push(fmn_vdframe *f, fmn_vdplist *l, int type) {     /* _VirtualDom_pushPatch at the current path */
  fmn_vdpatch *p = (fmn_vdpatch *)fmn_vdb_xalloc(sizeof(fmn_vdpatch));
  p->type = type;
  p->tdepth = f->tdepth;
  p->path = fmn_vdb_path_copy(f, &p->plen);
  if (l->n == l->cap) { l->cap = l->cap ? 2 * l->cap : 8; l->a = (fmn_vdpatch **)realloc(l->a, (size_t)l->cap * sizeof(fmn_vdpatch *)); if (l->a == NULL) fmn_oom(); }
  l->a[l->n++] = p;
  return p;
}
static fmn_vdentry *fmn_vdb_entry(fmn_vdframe *f, int tag, fmn_ref vnode) {
  fmn_vdentry *e = (fmn_vdentry *)fmn_vdb_xalloc(sizeof(fmn_vdentry));
  e->tag = tag; e->vnode = vnode; e->id = f->nentries;
  if (f->nentries == f->centries) { f->centries = f->centries ? 2 * f->centries : 8; f->entries = (fmn_vdentry **)realloc(f->entries, (size_t)f->centries * sizeof(fmn_vdentry *)); if (f->entries == NULL) fmn_oom(); }
  f->entries[f->nentries++] = e;
  return e;
}
static void fmn_vdb_ins(fmn_vdinsl *l, int has_index, int64_t index, fmn_vdentry *e) {
  if (l->n == l->cap) { l->cap = l->cap ? 2 * l->cap : 8; l->a = (fmn_vdins *)realloc(l->a, (size_t)l->cap * sizeof(fmn_vdins)); if (l->a == NULL) fmn_oom(); }
  l->a[l->n].index = index; l->a[l->n].has_index = has_index; l->a[l->n].entry = e; l->n++;
}
static void fmn_vdb_flist_free(fmn_vdflist *l) {
  int i;
  if (l == NULL) return;
  for (i = 0; i < l->n; i++) fmn_vdb_flist_free(l->a[i].sub);
  free(l->a); free(l);
}
static void fmn_vdb_plist_free(fmn_vdplist *l) {
  int i;
  for (i = 0; i < l->n; i++) {
    fmn_vdpatch *p = l->a[i];
    fmn_vdb_plist_free(&p->sub);
    fmn_vdb_flist_free(p->facts);
    free(p->inserts.a); free(p->ends.a); free(p->path); free(p);
  }
  free(l->a);
}

/* ---- equality as Elm's === on the values a diff compares ---- */
static int fmn_vdb_streq(fmn_ref a, fmn_ref b) {
  return a == b || (FMN_STR(a)->len == FMN_STR(b)->len && memcmp(FMN_STR(a)->data, FMN_STR(b)->data, (size_t)FMN_STR(a)->len) == 0);
}
static int fmn_vdb_same(fmn_ref a, fmn_ref b) {          /* functions, thunk arguments, taggers */
  if (a == b) return 1;
  if (a->tag != b->tag) return 0;
  if (a->tag == FMN_TAG_STRING) return fmn_vdb_streq(a, b);
  /* DOM-c: a closure without captures is a static (immortal) object; nptr counts only the reference captures */
#ifndef FMN_MT
  if (a->tag == FMN_TAG_CLOSURE) return a->rc >= FMN_IMMORTAL / 2 && b->rc >= FMN_IMMORTAL / 2 && ((fmn_clo *)a)->code == ((fmn_clo *)b)->code;
#else
  if (a->tag == FMN_TAG_CLOSURE) return FMN_IS_STATIC(a) && FMN_IS_STATIC(b) && ((fmn_clo *)a)->code == ((fmn_clo *)b)->code;
#endif
  return 0;
}
static int fmn_vdb_json_same(fmn_ref a, fmn_ref b) {     /* a property's Json value: JavaScript === */
  if (a == b) return a->tag != FMN_TAG_JFLOAT || ((fmn_jfloat *)a)->d == ((fmn_jfloat *)a)->d;
  if ((a->tag == FMN_TAG_JINT || a->tag == FMN_TAG_JFLOAT) && (b->tag == FMN_TAG_JINT || b->tag == FMN_TAG_JFLOAT)) {
    double x = a->tag == FMN_TAG_JINT ? (double)((fmn_jint *)a)->i : ((fmn_jfloat *)a)->d;
    double y = b->tag == FMN_TAG_JINT ? (double)((fmn_jint *)b)->i : ((fmn_jfloat *)b)->d;
    return fmn_f_eq(x, y);
  }
  if (a->tag != b->tag) return 0;
  switch (a->tag) {
  case FMN_TAG_STRING: return fmn_vdb_streq(a, b);
  case FMN_TAG_JBOOL: return ((fmn_jbool *)a)->b == ((fmn_jbool *)b)->b;
  case FMN_TAG_JNULL: return 1;
  default: return 0;
  }
}
/* the Handler of an EVENT fact (under its mapAttribute facts; the overlay's on wraps it in an EVH) */
static fmn_ref fmn_vdb_handler(fmn_ref fact) {
  fmn_ref h;
  while (fact->nptr == 3) fact = FMN_VD_FACT(fact)->value;
  h = FMN_VD_FACT(fact)->value;
  return h->tag == FMN_TAG_VD_EVH ? ((fmn_vdom_evh *)h)->handler : h;
}
static int fmn_vdb_event_same(fmn_ref x, fmn_ref y) { return fmn_vdev_event_same(x, y); }   /* _VirtualDom_equalEvents (DOM-c) */

/* ---- _VirtualDom_diffFacts ---- */
static fmn_vdflist *fmn_vdb_flist(int kind) { fmn_vdflist *l = (fmn_vdflist *)fmn_vdb_xalloc(sizeof(fmn_vdflist)); l->kind = kind; return l; }
static fmn_vdfitem *fmn_vdb_fput(fmn_vdflist **lp, int kind, fmn_ref key) {     /* a new key (never present), at its JS place */
  fmn_vdflist *l;
  int64_t ix = fmn_json_index_key(key);
  int at, i;
  if (*lp == NULL) *lp = fmn_vdb_flist(kind);
  l = *lp;
  if (l->n == l->cap) { l->cap = l->cap ? 2 * l->cap : 8; l->a = (fmn_vdfitem *)realloc(l->a, (size_t)l->cap * sizeof(fmn_vdfitem)); if (l->a == NULL) fmn_oom(); }
  at = l->n;
  if (ix >= 0) { at = 0; while (at < l->n && fmn_json_index_key(l->a[at].key) >= 0 && fmn_json_index_key(l->a[at].key) < ix) at++; }
  for (i = l->n; i > at; i--) l->a[i] = l->a[i - 1];
  l->n++;
  memset(&l->a[at], 0, sizeof(fmn_vdfitem));
  l->a[at].key = key; l->a[at].cat = -1;
  return &l->a[at];
}
static int64_t fmn_vdb_find(fmn_ref keys, fmn_ref key) {
  int64_t i, n = keys == NULL ? 0 : fmn_ja_length(keys);
  for (i = 0; i < n; i++) if (fmn_vdb_streq(fmn_ja_data(keys)[i].p, key)) return i;
  return -1;
}
/* x, y: FACTS or MAP objects (y NULL: the empty object); category: -1 at the top, else the MAP's kind */
static fmn_vdflist *fmn_vdb_diff_facts(fmn_ref x, fmn_ref y, int category) {
  fmn_vdflist *diff = NULL;
  fmn_ref xk = ((fmn_vdom_facts *)x)->keys, xv = ((fmn_vdom_facts *)x)->vals;
  fmn_ref yk = y ? ((fmn_vdom_facts *)y)->keys : NULL, yv = y ? ((fmn_vdom_facts *)y)->vals : NULL;
  int64_t i, n = fmn_ja_length(xk), m = yk ? fmn_ja_length(yk) : 0;
  for (i = 0; i < n; i++) {
    fmn_ref key = fmn_ja_data(xk)[i].p, xval = fmn_ja_data(xv)[i].p, yval;
    int64_t j;
    if (category < 0 && xval->tag == FMN_TAG_VD_MAP) {
      int64_t k = fmn_vdb_find(yk, key);
      fmn_vdflist *sub = fmn_vdb_diff_facts(xval, k >= 0 ? fmn_ja_data(yv)[k].p : NULL, FMN_VD_MAPO(xval)->kind);
      if (sub != NULL) { fmn_vdfitem *it = fmn_vdb_fput(&diff, category, key); it->cat = FMN_VD_MAPO(xval)->kind; it->sub = sub; }
      continue;
    }
    j = fmn_vdb_find(yk, key);
    if (j < 0) {                                         /* removed */
      fmn_vdfitem *it = fmn_vdb_fput(&diff, category, key);
      if (category < 0) it->op = xval->tag == FMN_TAG_STRING ? FMN_VDF_EMPTY : FMN_VDF_NULL;
      else if (category == FMN_VD_STYLE) it->op = FMN_VDF_EMPTY;
      else { it->op = FMN_VDF_REMOVE; if (category == FMN_VD_ATTR_NS) it->ns = ((fmn_vdom_nsval *)xval)->ns; }
      continue;
    }
    yval = fmn_ja_data(yv)[j].p;
    {
      int isVC = category < 0 && (fmn_vdom_streq(key, "value") || fmn_vdom_streq(key, "checked"));
      int same = category < 0 ? fmn_vdb_json_same(xval, yval)
               : category == FMN_VD_STYLE || category == FMN_VD_ATTR ? fmn_vdb_streq(xval, yval)
               : category == FMN_VD_ATTR_NS ? xval == yval : 0;
      if ((same && !isVC) || (category == FMN_VD_EVENT && fmn_vdb_event_same(xval, yval))) continue;
    }
    { fmn_vdfitem *it = fmn_vdb_fput(&diff, category, key); it->op = FMN_VDF_SET; it->val = yval; }
  }
  for (i = 0; i < m; i++) {
    fmn_ref key = fmn_ja_data(yk)[i].p, yval = fmn_ja_data(yv)[i].p;
    if (fmn_vdb_find(xk, key) >= 0) continue;
    { fmn_vdfitem *it = fmn_vdb_fput(&diff, category, key);
      it->op = FMN_VDF_SET; it->val = yval;
      if (category < 0 && yval->tag == FMN_TAG_VD_MAP) it->cat = FMN_VD_MAPO(yval)->kind; }
  }
  return diff;
}

/* ---- _VirtualDom_diffHelp ---- */
static void fmn_vdb_diff(fmn_vdframe *f, fmn_ref x, fmn_ref y, fmn_vdplist *patches);

static int fmn_vdb_tagger_chain(fmn_ref t, fmn_ref *fs, int max, fmn_ref *sub) {   /* the nested taggers and the node below them */
  int n = 0;
  while (t->tag == FMN_TAG_VD_TAGGER) { if (n < max) fs[n] = ((fmn_vdom_tagger *)t)->tagger; n++; t = ((fmn_vdom_tagger *)t)->node; }
  *sub = t;
  return n;
}
/* COMPAT-FIX2: two records in their boxes, field by field: *d is their shape (generated, Firmiana.Mono.CGen.LazyShape) after the `(`, and
   after its `)` at the end if they are the same. The references of a box come first, then the scalars, each aligned to its size: only
   the fields are compared, never the padding, and nothing behind a reference but a String and a record in a box of its own. */
static int fmn_vdb_box_same(fmn_ref p, fmn_ref q, const char **d) {
  size_t off = sizeof(fmn_hdr) + p->nptr * sizeof(fmn_ref);
  int r = 0;
  if (p == q) { int depth = 1; while (depth > 0) { char c = *(*d)++; depth += c == '(' ? 1 : c == ')' ? -1 : 0; } return 1; }
  if (p->tag != FMN_TAG_BOX || q->tag != FMN_TAG_BOX || p->nptr != q->nptr) return 0;
  for (;;) {
    char c = *(*d)++;
    if (c == ')') return 1;
    if (c == 'p' || c == '(') {
      fmn_ref x = ((fmn_ref *)(void *)(p + 1))[r], y = ((fmn_ref *)(void *)(q + 1))[r];
      r++;
      if (!(c == 'p' ? fmn_vdb_same(x, y) : fmn_vdb_box_same(x, y, d))) return 0;
    } else {
      size_t size = c == 'e' ? 1 : c == 'c' ? 4 : 8;
      off = (off + size - 1) / size * size;
      if (memcmp((char *)p + off, (char *)q + off, size) != 0) return 0;
      off += size;
    }
  }
}
static int fmn_vdb_thunk_same(fmn_ref x, fmn_ref y) {
  fmn_vdom_thunk *a = FMN_VD_THUNK(x), *b = FMN_VD_THUNK(y);
  uint32_t i;
  int r = 0;
  if (a->nargs != b->nargs || !fmn_vdb_same(a->func, b->func)) return 0;
  for (i = 0; i < a->nargs; i++) {
    if (a->codes[i] != b->codes[i]) return 0;
    if (a->codes[i] == 'p' || a->codes[i] == 's') {
      fmn_ref p = a->refs[r], q = b->refs[r];
      r++;
      if (a->codes[i] == 's') {      /* one polymorphic view can get records of two shapes (INTEG-44): then the arguments differ */
        const char *s = (const char *)(intptr_t)a->words[i].i, *t = (const char *)(intptr_t)b->words[i].i, *d = s + 1;
        if ((s != t && strcmp(s, t) != 0) || !fmn_vdb_box_same(p, q, &d)) return 0;
      }
      else if (!fmn_vdb_same(p, q)) return 0;
    } else if (memcmp(&a->words[i], &b->words[i], sizeof(fmn_word)) != 0) return 0;
  }
  return 1;
}

static void fmn_vdb_diff_kids(fmn_vdframe *f, fmn_ref xp, fmn_ref yp, fmn_vdplist *patches) {
  fmn_ref xk = FMN_VD_NODE(xp)->kids, yk = FMN_VD_NODE(yp)->kids;
  int64_t xLen = fmn_ja_length(xk), yLen = fmn_ja_length(yk), i, minLen;
  if (xLen > yLen) { fmn_vdpatch *p = fmn_vdb_push(f, patches, FMN_VDP_REMOVE_LAST); p->len = yLen; p->diff = xLen - yLen; }
  else if (xLen < yLen) { fmn_vdpatch *p = fmn_vdb_push(f, patches, FMN_VDP_APPEND); p->len = xLen; p->kids = yk; }
  minLen = xLen < yLen ? xLen : yLen;
  for (i = 0; i < minLen; i++) {
    fmn_vdb_path_push(f, (int32_t)i);
    fmn_vdb_diff(f, fmn_ja_data(xk)[i].p, fmn_ja_data(yk)[i].p, patches);
    f->plen--;
  }
}

/* the `changes` dictionary of one keyed diff: key bytes -> entry (open addressing) */
typedef struct fmn_vdkey { char *k; size_t n; fmn_vdentry *e; } fmn_vdkey;
typedef struct fmn_vdmap { fmn_vdkey *a; size_t cap, n; } fmn_vdmap;
static uint64_t fmn_vdb_hash(const char *k, size_t n) { uint64_t h = 1469598103934665603ull; size_t i; for (i = 0; i < n; i++) { h ^= (unsigned char)k[i]; h *= 1099511628211ull; } return h; }
static fmn_vdkey *fmn_vdb_slot(fmn_vdmap *m, const char *k, size_t n) {
  size_t i;
  if (2 * (m->n + 1) > m->cap) {
    fmn_vdkey *old = m->a;
    size_t oc = m->cap, j;
    m->cap = m->cap ? 2 * m->cap : 64;
    m->a = (fmn_vdkey *)fmn_vdb_xalloc(m->cap * sizeof(fmn_vdkey));
    for (j = 0; j < oc; j++) if (old[j].k != NULL) { fmn_vdkey *s = fmn_vdb_slot(m, old[j].k, old[j].n); *s = old[j]; }
    free(old);
  }
  for (i = (size_t)fmn_vdb_hash(k, n) & (m->cap - 1); m->a[i].k != NULL; i = (i + 1) & (m->cap - 1))
    if (m->a[i].n == n && memcmp(m->a[i].k, k, n) == 0) return &m->a[i];
  return &m->a[i];
}
static fmn_vdentry *fmn_vdb_get(fmn_vdmap *m, const char *k, size_t n) { fmn_vdkey *s = fmn_vdb_slot(m, k, n); return s->k != NULL ? s->e : NULL; }
static void fmn_vdb_set(fmn_vdmap *m, const char *k, size_t n, fmn_vdentry *e) {
  fmn_vdkey *s = fmn_vdb_slot(m, k, n);
  if (s->k == NULL) { s->k = (char *)fmn_vdb_xalloc(n + 1); memcpy(s->k, k, n); s->n = n; m->n++; }
  s->e = e;
}
static void fmn_vdb_map_free(fmn_vdmap *m) { size_t i; for (i = 0; i < m->cap; i++) free(m->a[i].k); free(m->a); }
#define FMN_VDB_POSTFIX "_elmW6BL"

/* _VirtualDom_insertNode; key (k, n) */
static void fmn_vdb_insert(fmn_vdframe *f, fmn_vdmap *changes, const char *k, size_t n, fmn_ref vnode, int has_index, int64_t yIndex, fmn_vdinsl *inserts) {
  fmn_vdentry *e = fmn_vdb_get(changes, k, n);
  if (e == NULL) {
    e = fmn_vdb_entry(f, FMN_VDE_INSERT, vnode);
    e->has_index = has_index; e->index = yIndex;
    fmn_vdb_ins(inserts, has_index, yIndex, e);
    fmn_vdb_set(changes, k, n, e);
    return;
  }
  if (e->tag == FMN_VDE_REMOVE) {
    int32_t *saved = f->path; int splen = f->plen, spcap = f->pcap;
    fmn_vdpatch *rm = e->data;
    fmn_vdb_ins(inserts, has_index, yIndex, e);
    e->tag = FMN_VDE_MOVE;
    /* the sub-patches are diffed at the removed node's place */
    f->path = (int32_t *)fmn_vdb_xalloc((size_t)(e->plen + 1) * sizeof(int32_t)); f->pcap = e->plen + 1; f->plen = e->plen;
    if (e->plen) memcpy(f->path, e->path, (size_t)e->plen * sizeof(int32_t));
    fmn_vdb_diff(f, e->vnode, vnode, &rm->sub);
    free(f->path); f->path = saved; f->plen = splen; f->pcap = spcap;
    e->has_index = has_index; e->index = yIndex;
    rm->has_data = 1; rm->entry = e;
    return;
  }
  {                                                       /* a duplicate key */
    char *k2 = (char *)fmn_vdb_xalloc(n + sizeof(FMN_VDB_POSTFIX));
    memcpy(k2, k, n); memcpy(k2 + n, FMN_VDB_POSTFIX, sizeof(FMN_VDB_POSTFIX) - 1);
    fmn_vdb_insert(f, changes, k2, n + sizeof(FMN_VDB_POSTFIX) - 1, vnode, has_index, yIndex, inserts);
    free(k2);
  }
}
/* _VirtualDom_removeNode at the current path */
static void fmn_vdb_remove(fmn_vdframe *f, fmn_vdmap *changes, fmn_vdplist *local, const char *k, size_t n, fmn_ref vnode) {
  fmn_vdentry *e = fmn_vdb_get(changes, k, n);
  if (e == NULL) {
    fmn_vdpatch *p = fmn_vdb_push(f, local, FMN_VDP_REMOVE);
    e = fmn_vdb_entry(f, FMN_VDE_REMOVE, vnode);
    e->path = fmn_vdb_path_copy(f, &e->plen);
    e->data = p;
    fmn_vdb_set(changes, k, n, e);
    return;
  }
  if (e->tag == FMN_VDE_INSERT) {
    fmn_vdplist sub = { NULL, 0, 0 };
    fmn_vdpatch *p;
    e->tag = FMN_VDE_MOVE;
    fmn_vdb_diff(f, vnode, e->vnode, &sub);
    p = fmn_vdb_push(f, local, FMN_VDP_REMOVE);
    p->has_data = 1; p->entry = e; p->sub = sub;
    return;
  }
  {
    char *k2 = (char *)fmn_vdb_xalloc(n + sizeof(FMN_VDB_POSTFIX));
    memcpy(k2, k, n); memcpy(k2 + n, FMN_VDB_POSTFIX, sizeof(FMN_VDB_POSTFIX) - 1);
    fmn_vdb_remove(f, changes, local, k2, n + sizeof(FMN_VDB_POSTFIX) - 1, vnode);
    free(k2);
  }
}
#define FMN_VDB_KEY(ks, i) FMN_STR(fmn_ja_data(ks)[i].p)->data, (size_t)FMN_STR(fmn_ja_data(ks)[i].p)->len

static void fmn_vdb_diff_keyed(fmn_vdframe *f, fmn_ref xp, fmn_ref yp, fmn_vdplist *patches) {
  fmn_vdplist local = { NULL, 0, 0 };
  fmn_vdmap changes = { NULL, 0, 0 };
  fmn_vdinsl inserts = { NULL, 0, 0 }, ends = { NULL, 0, 0 };
  int hasEnds = 0;
  fmn_ref xkids = FMN_VD_NODE(xp)->kids, ykids = FMN_VD_NODE(yp)->kids, xkeys = FMN_VD_NODE(xp)->keys, ykeys = FMN_VD_NODE(yp)->keys;
  int64_t xLen = fmn_ja_length(xkids), yLen = fmn_ja_length(ykids), xIndex = 0, yIndex = 0;
#define XN(i) fmn_ja_data(xkids)[i].p
#define YN(i) fmn_ja_data(ykids)[i].p
#define AT(i, stmt) do { fmn_vdb_path_push(f, (int32_t)(i)); stmt; f->plen--; } while (0)
  while (xIndex < xLen && yIndex < yLen) {
    fmn_ref xKey = fmn_ja_data(xkeys)[xIndex].p, yKey = fmn_ja_data(ykeys)[yIndex].p;
    int hasXNext = xIndex + 1 < xLen, hasYNext = yIndex + 1 < yLen, newMatch = 0, oldMatch = 0;
    if (fmn_vdb_streq(xKey, yKey)) {
      AT(xIndex, fmn_vdb_diff(f, XN(xIndex), YN(yIndex), &local));
      xIndex++; yIndex++;
      continue;
    }
    if (hasXNext) oldMatch = fmn_vdb_streq(yKey, fmn_ja_data(xkeys)[xIndex + 1].p);
    if (hasYNext) newMatch = fmn_vdb_streq(xKey, fmn_ja_data(ykeys)[yIndex + 1].p);
    if (newMatch && oldMatch) {                           /* swap x and y */
      AT(xIndex, fmn_vdb_diff(f, XN(xIndex), YN(yIndex + 1), &local));
      fmn_vdb_insert(f, &changes, FMN_VDB_KEY(xkeys, xIndex), YN(yIndex), 1, yIndex, &inserts);
      AT(xIndex + 1, fmn_vdb_remove(f, &changes, &local, FMN_VDB_KEY(xkeys, xIndex), XN(xIndex + 1)));
      xIndex += 2; yIndex += 2;
      continue;
    }
    if (newMatch) {                                       /* insert y */
      fmn_vdb_insert(f, &changes, FMN_VDB_KEY(ykeys, yIndex), YN(yIndex), 1, yIndex, &inserts);
      AT(xIndex, fmn_vdb_diff(f, XN(xIndex), YN(yIndex + 1), &local));
      xIndex += 1; yIndex += 2;
      continue;
    }
    if (oldMatch) {                                       /* remove x */
      AT(xIndex, fmn_vdb_remove(f, &changes, &local, FMN_VDB_KEY(xkeys, xIndex), XN(xIndex)));
      AT(xIndex + 1, fmn_vdb_diff(f, XN(xIndex + 1), YN(yIndex), &local));
      xIndex += 2; yIndex += 1;
      continue;
    }
    if (hasXNext && hasYNext && fmn_vdb_streq(fmn_ja_data(xkeys)[xIndex + 1].p, fmn_ja_data(ykeys)[yIndex + 1].p)) {   /* remove x, insert y */
      AT(xIndex, fmn_vdb_remove(f, &changes, &local, FMN_VDB_KEY(xkeys, xIndex), XN(xIndex)));
      fmn_vdb_insert(f, &changes, FMN_VDB_KEY(ykeys, yIndex), YN(yIndex), 1, yIndex, &inserts);
      AT(xIndex + 1, fmn_vdb_diff(f, XN(xIndex + 1), YN(yIndex + 1), &local));
      xIndex += 2; yIndex += 2;
      continue;
    }
    break;
  }
  while (xIndex < xLen) {
    AT(xIndex, fmn_vdb_remove(f, &changes, &local, FMN_VDB_KEY(xkeys, xIndex), XN(xIndex)));
    xIndex++;
  }
  while (yIndex < yLen) {
    hasEnds = 1;
    fmn_vdb_insert(f, &changes, FMN_VDB_KEY(ykeys, yIndex), YN(yIndex), 0, 0, &ends);
    yIndex++;
  }
#undef XN
#undef YN
#undef AT
  if (local.n > 0 || inserts.n > 0 || hasEnds) {
    fmn_vdpatch *p = fmn_vdb_push(f, patches, FMN_VDP_REORDER);
    p->sub = local; p->inserts = inserts; p->ends = ends; p->has_ends = hasEnds;
  } else { free(local.a); free(inserts.a); free(ends.a); }
  fmn_vdb_map_free(&changes);
}

static void fmn_vdb_diff(fmn_vdframe *f, fmn_ref x, fmn_ref y, fmn_vdplist *patches) {
  unsigned xt, yt;
  int dekeyed = 0;
  if (x == y) return;
  xt = x->tag; yt = y->tag;
  if (xt != yt) {
    if (xt == FMN_TAG_VD_NODE && yt == FMN_TAG_VD_KEYED) { dekeyed = 1; yt = FMN_TAG_VD_NODE; }     /* _VirtualDom_dekey */
    else { fmn_vdb_push(f, patches, FMN_VDP_REDRAW)->node = y; return; }
  }
  switch (yt) {
  case FMN_TAG_VD_THUNK: {
    fmn_vdom_thunk *ty = FMN_VD_THUNK(y);
    fmn_vdplist sub = { NULL, 0, 0 };
    fmn_ref xn = fmn_vdom_force(x);
    if (fmn_vdb_thunk_same(x, y)) {
      fmn_ref old = ty->node;
      fmn_vdb_lazy_hit++;
      FMN_RC_DUP(xn);
      ty->node = xn;
      if (old != (fmn_ref)&fmn_nul0) FMN_RC_DROP(old);
      return;
    }
    fmn_vdb_lazy_miss++;
    fmn_vdb_diff(f, xn, fmn_vdom_force(y), &sub);
    if (sub.n > 0) fmn_vdb_push(f, patches, FMN_VDP_THUNK)->sub = sub;
    else free(sub.a);
    return; }
  case FMN_TAG_VD_TAGGER: {
    fmn_ref xf[64], yf[64], xs, ys;
    int nx = fmn_vdb_tagger_chain(x, xf, 64, &xs), ny = fmn_vdb_tagger_chain(y, yf, 64, &ys), nesting = nx > 1 || ny > 1, i, same = 1, td;
    if (nesting && nx != ny) { fmn_vdb_push(f, patches, FMN_VDP_REDRAW)->node = y; return; }
    if (nx > 64) same = 0;
    for (i = 0; i < nx && i < 64 && same; i++) same = fmn_vdb_same(xf[i], yf[i]);
    if (!same) fmn_vdb_push(f, patches, FMN_VDP_TAGGER)->node = y;
    td = f->tdepth; f->tdepth = f->plen;              /* below the taggers: their DOM node's elm_event_node_ref */
    fmn_vdb_diff(f, xs, ys, patches);
    f->tdepth = td;
    return; }
  case FMN_TAG_VD_TEXT:
    if (!fmn_vdb_streq(((fmn_vdom_text_o *)x)->text, ((fmn_vdom_text_o *)y)->text)) fmn_vdb_push(f, patches, FMN_VDP_TEXT)->node = ((fmn_vdom_text_o *)y)->text;
    return;
  case FMN_TAG_VD_NODE:
  case FMN_TAG_VD_KEYED: {
    fmn_vdom_node_o *a = FMN_VD_NODE(x), *b = FMN_VD_NODE(y);
    fmn_vdflist *fd;
    if (!fmn_vdb_streq(a->tag, b->tag) || !fmn_vdb_streq(a->ns, b->ns)) { fmn_vdb_push(f, patches, FMN_VDP_REDRAW)->node = y; return; }
    fd = fmn_vdb_diff_facts(a->facts, b->facts, -1);
    if (fd != NULL) fmn_vdb_push(f, patches, FMN_VDP_FACTS)->facts = fd;
    if (yt == FMN_TAG_VD_KEYED && !dekeyed) fmn_vdb_diff_keyed(f, x, y, patches);
    else fmn_vdb_diff_kids(f, x, y, patches);
    return; }
  default:
    return;                                               /* CUSTOM: never built on the C path */
  }
}

/* ---- the buffer ---- */
typedef struct fmn_vdbuf { uint32_t *w; size_t nw, cw; char *b; size_t nb, cb; } fmn_vdbuf;
static void fmn_vdb_w(fmn_vdbuf *o, uint32_t v) {
  if (o->nw == o->cw) { o->cw = o->cw ? 2 * o->cw : 256; o->w = (uint32_t *)realloc(o->w, o->cw * sizeof(uint32_t)); if (o->w == NULL) fmn_oom(); }
  o->w[o->nw++] = v;
}
static void fmn_vdb_bytes(fmn_vdbuf *o, const char *p, size_t n) {
  fmn_vdb_w(o, (uint32_t)o->nb); fmn_vdb_w(o, (uint32_t)n);
  if (o->nb + n > o->cb) { while (o->nb + n > o->cb) o->cb = o->cb ? 2 * o->cb : 1024; o->b = (char *)realloc(o->b, o->cb); if (o->b == NULL) fmn_oom(); }
  if (n) memcpy(o->b + o->nb, p, n);
  o->nb += n;
}
static void fmn_vdb_str(fmn_vdbuf *o, fmn_ref s) { fmn_vdb_bytes(o, FMN_STR(s)->data, (size_t)FMN_STR(s)->len); }
static void fmn_vdb_cstr(fmn_vdbuf *o, const char *s) { fmn_vdb_bytes(o, s, strlen(s)); }

static void fmn_vdb_prop(fmn_vdbuf *o, fmn_ref v) {
  switch (v->tag) {
  case FMN_TAG_STRING: fmn_vdb_w(o, 0); fmn_vdb_str(o, v); break;
  case FMN_TAG_JINT: case FMN_TAG_JFLOAT: {
    double d = v->tag == FMN_TAG_JINT ? (double)((fmn_jint *)v)->i : ((fmn_jfloat *)v)->d;
    uint64_t u; memcpy(&u, &d, 8);
    fmn_vdb_w(o, 1); fmn_vdb_w(o, (uint32_t)u); fmn_vdb_w(o, (uint32_t)(u >> 32)); break; }
  case FMN_TAG_JBOOL: fmn_vdb_w(o, 2); fmn_vdb_w(o, ((fmn_jbool *)v)->b ? 1u : 0u); break;
  case FMN_TAG_JNULL: fmn_vdb_w(o, 3); break;
  default: { fmn_ref t = fmn_json_encode(0, v); fmn_vdb_w(o, 4); fmn_vdb_str(o, t); FMN_RC_DROP(t); break; }
  }
}
static int fmn_vdb_handler_tag(fmn_ref fact) { return (int)fmn_vdb_handler(fact)->tag; }
/* one entry of a category: value v (NULL: removed) */
static void fmn_vdb_cat_item(fmn_vdbuf *o, int kind, fmn_ref key, fmn_ref v, fmn_ref ns, int op) {
  fmn_vdb_w(o, (uint32_t)kind); fmn_vdb_str(o, key);
  switch (kind) {
  case FMN_VD_EVENT:
    if (op == FMN_VDF_SET) { fmn_vdb_w(o, (uint32_t)fmn_vdb_handler_tag(v)); fmn_vdb_w(o, fmn_vdev_fact_id(v)); } else fmn_vdb_w(o, 255u);
    break;
  case FMN_VD_STYLE: if (op == FMN_VDF_SET) fmn_vdb_str(o, v); else fmn_vdb_cstr(o, ""); break;
  case FMN_VD_ATTR: fmn_vdb_w(o, op == FMN_VDF_SET); if (op == FMN_VDF_SET) fmn_vdb_str(o, v); break;
  default:                                              /* ATTR_NS */
    if (op == FMN_VDF_SET) { fmn_vdb_str(o, ((fmn_vdom_nsval *)v)->ns); fmn_vdb_w(o, 1); fmn_vdb_str(o, ((fmn_vdom_nsval *)v)->value); }
    else { fmn_vdb_str(o, ns); fmn_vdb_w(o, 0); }
    break;
  }
}
static void fmn_vdb_map_items(fmn_vdbuf *o, fmn_ref map, uint32_t *count) {
  fmn_ref k = FMN_VD_MAPO(map)->keys, v = FMN_VD_MAPO(map)->vals;
  int64_t i, n = fmn_ja_length(k);
  for (i = 0; i < n; i++) { fmn_vdb_cat_item(o, FMN_VD_MAPO(map)->kind, fmn_ja_data(k)[i].p, fmn_ja_data(v)[i].p, NULL, FMN_VDF_SET); (*count)++; }
}
static void fmn_vdb_facts_all(fmn_vdbuf *o, fmn_ref facts) {     /* every fact (render) */
  size_t at = o->nw;
  uint32_t count = 0;
  fmn_ref k = ((fmn_vdom_facts *)facts)->keys, v = ((fmn_vdom_facts *)facts)->vals;
  int64_t i, n = fmn_ja_length(k);
  fmn_vdb_w(o, 0);
  for (i = 0; i < n; i++) {
    fmn_ref val = fmn_ja_data(v)[i].p;
    if (val->tag == FMN_TAG_VD_MAP) fmn_vdb_map_items(o, val, &count);
    else { fmn_vdb_w(o, FMN_VD_PROP); fmn_vdb_str(o, fmn_ja_data(k)[i].p); fmn_vdb_prop(o, val); count++; }
  }
  o->w[at] = count;
}
static void fmn_vdb_facts_diff(fmn_vdbuf *o, fmn_vdflist *d) {
  size_t at = o->nw;
  uint32_t count = 0;
  int i, j;
  fmn_vdb_w(o, 0);
  for (i = 0; i < d->n; i++) {
    fmn_vdfitem *it = &d->a[i];
    if (it->sub != NULL) {
      for (j = 0; j < it->sub->n; j++) { fmn_vdfitem *s = &it->sub->a[j]; fmn_vdb_cat_item(o, it->cat, s->key, s->val, s->ns, s->op); count++; }
    } else if (it->cat >= 0) fmn_vdb_map_items(o, it->val, &count);       /* a category new in y: all of it */
    else {
      fmn_vdb_w(o, FMN_VD_PROP); fmn_vdb_str(o, it->key);
      if (it->op == FMN_VDF_SET) fmn_vdb_prop(o, it->val);
      else if (it->op == FMN_VDF_EMPTY) { fmn_vdb_w(o, 0); fmn_vdb_cstr(o, ""); }
      else fmn_vdb_w(o, 3);
      count++;
    }
  }
  o->w[at] = count;
}
static void fmn_vdb_vnode(fmn_vdbuf *o, fmn_ref n) {
  while (n->tag == FMN_TAG_VD_THUNK) n = fmn_vdom_force(n);
  switch (n->tag) {
  case FMN_TAG_VD_TEXT: fmn_vdb_w(o, 0); fmn_vdb_str(o, ((fmn_vdom_text_o *)n)->text); break;
  case FMN_TAG_VD_TAGGER: {
    fmn_ref sub = n;
    while (sub->tag == FMN_TAG_VD_TAGGER) sub = ((fmn_vdom_tagger *)sub)->node;
    fmn_vdb_w(o, 2); fmn_vdb_w(o, fmn_vdev_chain_id(n)); fmn_vdb_vnode(o, sub);
    break; }
  default: {
    fmn_vdom_node_o *e = FMN_VD_NODE(n);
    int64_t i, k = fmn_ja_length(e->kids);
    fmn_vdb_w(o, 1); fmn_vdb_str(o, e->tag); fmn_vdb_str(o, e->ns);
    fmn_vdb_facts_all(o, e->facts);
    fmn_vdb_w(o, (uint32_t)k);
    for (i = 0; i < k; i++) fmn_vdb_vnode(o, fmn_ja_data(e->kids)[i].p);
    break; }
  }
}
static void fmn_vdb_patches(fmn_vdbuf *o, fmn_vdplist *l) {
  int i, k;
  fmn_vdb_w(o, (uint32_t)l->n);
  for (i = 0; i < l->n; i++) {
    fmn_vdpatch *p = l->a[i];
    fmn_vdb_kinds[p->type]++;
    fmn_vdb_w(o, (uint32_t)p->type); fmn_vdb_w(o, (uint32_t)p->plen);
    for (k = 0; k < p->plen; k++) fmn_vdb_w(o, (uint32_t)p->path[k]);
    fmn_vdb_w(o, (uint32_t)(p->tdepth + 1));
    switch (p->type) {
    case FMN_VDP_REDRAW: fmn_vdb_vnode(o, p->node); break;
    case FMN_VDP_FACTS: fmn_vdb_facts_diff(o, p->facts); break;
    case FMN_VDP_TEXT: fmn_vdb_str(o, p->node); break;
    case FMN_VDP_THUNK: fmn_vdb_patches(o, &p->sub); break;
    case FMN_VDP_TAGGER: fmn_vdb_w(o, fmn_vdev_chain_id(p->node)); break;
    case FMN_VDP_REMOVE_LAST: fmn_vdb_w(o, (uint32_t)p->len); fmn_vdb_w(o, (uint32_t)p->diff); break;
    case FMN_VDP_APPEND: {
      int64_t j, n = fmn_ja_length(p->kids);
      fmn_vdb_w(o, (uint32_t)p->len); fmn_vdb_w(o, (uint32_t)(n - p->len));
      for (j = p->len; j < n; j++) fmn_vdb_vnode(o, fmn_ja_data(p->kids)[j].p);
      break; }
    case FMN_VDP_REMOVE:
      fmn_vdb_w(o, (uint32_t)p->has_data);
      if (p->has_data) { fmn_vdb_w(o, (uint32_t)p->entry->id); fmn_vdb_patches(o, &p->sub); }
      break;
    default:                                              /* REORDER */
      fmn_vdb_patches(o, &p->sub);
      fmn_vdb_w(o, (uint32_t)p->inserts.n);
      for (k = 0; k < p->inserts.n; k++) { fmn_vdb_w(o, (uint32_t)p->inserts.a[k].index); fmn_vdb_w(o, (uint32_t)p->inserts.a[k].entry->id); }
      fmn_vdb_w(o, (uint32_t)p->has_ends);
      fmn_vdb_w(o, (uint32_t)p->ends.n);
      for (k = 0; k < p->ends.n; k++) fmn_vdb_w(o, (uint32_t)p->ends.a[k].entry->id);
      break;
    }
  }
}
/* the frame's patches of x -> y as one buffer (malloc'd; *len bytes); *npatches: the number at the top */
static uint8_t *fmn_vdom_diff_buffer(fmn_ref x, fmn_ref y, size_t *len, int *npatches) {
  fmn_vdframe f;
  fmn_vdplist top = { NULL, 0, 0 };
  fmn_vdbuf o;
  uint8_t *out;
  int i;
  memset(&f, 0, sizeof f); memset(&o, 0, sizeof o);
  f.tdepth = -1;
  fmn_vdb_diff(&f, x, y, &top);
  fmn_vdb_w(&o, 0x31424446u); fmn_vdb_w(&o, 0);
  fmn_vdb_w(&o, (uint32_t)f.nentries);
  for (i = 0; i < f.nentries; i++) {
    fmn_vdentry *e = f.entries[i];
    if (e->tag == FMN_VDE_MOVE) fmn_vdb_moves++;
    fmn_vdb_w(&o, (uint32_t)e->tag); fmn_vdb_w(&o, (uint32_t)e->has_index); fmn_vdb_w(&o, (uint32_t)e->index);
    if (e->tag == FMN_VDE_INSERT) fmn_vdb_vnode(&o, e->vnode);
  }
  fmn_vdb_patches(&o, &top);
  o.w[1] = (uint32_t)o.nw;
  *npatches = top.n;
  *len = o.nw * 4 + o.nb;
  out = (uint8_t *)fmn_vdb_xalloc(*len);
  for (i = 0; (size_t)i < o.nw; i++) { uint32_t v = o.w[i]; out[4 * i] = (uint8_t)v; out[4 * i + 1] = (uint8_t)(v >> 8); out[4 * i + 2] = (uint8_t)(v >> 16); out[4 * i + 3] = (uint8_t)(v >> 24); }
  if (o.nb) memcpy(out + o.nw * 4, o.b, o.nb);
  free(o.w); free(o.b);
  fmn_vdb_plist_free(&top);
  for (i = 0; i < f.nentries; i++) { free(f.entries[i]->path); free(f.entries[i]); }
  free(f.entries); free(f.path);
  return out;
}

/* ---- the root: Elm's _VirtualDom_virtualize of the program's DOM node (WASM: given by the shim; natively an empty div) ---- */
static fmn_ref fmn_vdb_mkstr(const uint8_t *bytes, const uint32_t *w, size_t *i) { fmn_ref s = fmn_str_new((const char *)bytes + w[*i], (int64_t)w[*i + 1]); *i += 2; return s; }
static fmn_ref fmn_vdb_virtual(const uint8_t *bytes, const uint32_t *w, size_t *i) {
  uint32_t kind = w[(*i)++];
  if (kind == 0) { fmn_ref s = fmn_vdb_mkstr(bytes, w, i), t = fmn_vdom_text(s); FMN_RC_DROP(s); return t; }
  {
    fmn_vdom_node_o *o = (fmn_vdom_node_o *)fmn_alloc(sizeof(fmn_vdom_node_o), FMN_TAG_VD_NODE, 4);
    fmn_vdom_facts *fs = (fmn_vdom_facts *)fmn_alloc(sizeof(fmn_vdom_facts), FMN_TAG_VD_FACTS, 2);
    uint32_t na, nk, j;
    int64_t desc = 0;
    o->tag = fmn_vdb_mkstr(bytes, w, i);
    o->ns = fmn_vdom_sstr_ref(0);
    o->keys = NULL;
    na = w[(*i)++];
    fs->keys = fmn_ja_new(na ? 1 : 0, FMN_TAG_VEC_REF);
    fs->vals = fmn_ja_new(na ? 1 : 0, FMN_TAG_VEC_REF);
    if (na) {
      fmn_vdom_map_o *mp = (fmn_vdom_map_o *)fmn_alloc(sizeof(fmn_vdom_map_o), FMN_TAG_VD_MAP, 2);
      fmn_vdom_om m = { NULL, NULL, 0, 0 };
      for (j = 0; j < na; j++) { fmn_ref k = fmn_vdb_mkstr(bytes, w, i), v = fmn_vdb_mkstr(bytes, w, i); fmn_vdom_om_put(&m, k, v); FMN_RC_DROP(k); }
      fmn_vdom_om_arrays(&m, &mp->keys, &mp->vals);
      mp->kind = FMN_VD_ATTR;
      fmn_ja_data(fs->keys)[0].p = fmn_vdom_sstr_ref(1 + FMN_VD_ATTR);
      fmn_ja_data(fs->vals)[0].p = &mp->h;
    }
    o->facts = &fs->h;
    nk = w[(*i)++];
    o->kids = fmn_ja_new(nk, FMN_TAG_VEC_REF);
    for (j = 0; j < nk; j++) { fmn_ref k = fmn_vdb_virtual(bytes, w, i); fmn_ja_data(o->kids)[j].p = k; desc += fmn_vdom_desc_of(k); }
    o->desc = desc + nk;
    return &o->h;
  }
}

/* ---- the frames of a browser program ---- */
static fmn_ref fmn_browser_view(void);                    /* the generated C: view of the model slot (owned result) */
static FMN_UNUSED int fmn_browser_kind_of(void);          /* DOM-d, the generated C: 0 sandbox or element, 1 document, 2 application */
static fmn_ref fmn_browser_curr;                          /* the node drawn last (Elm's currNode) */
static FMN_UNUSED int fmn_browser_frames;
static int fmn_browser_sync;                              /* DOM-c: the next step is Elm's stepper with isSync (stopPropagation) */
static fmn_ref fmn_browser_title_new, fmn_browser_title_last;   /* DOM-d: the title of the view being drawn, and the one set last */
static FMN_UNUSED void (*fmn_browser_url_change_fn)(void);           /* DOM-d, an application: Elm's key() (onUrlChange of the location) */
static FMN_UNUSED void (*fmn_browser_url_request_fn)(fmn_ref href);  /* DOM-d, an application: the link's send (onUrlRequest; href consumed) */

/* DOM-d: the view of a document gives its title (consumed) before its body is diffed */
static FMN_UNUSED void fmn_browser_set_title(fmn_ref t) {
  if (fmn_browser_title_new != NULL) FMN_RC_DROP(fmn_browser_title_new);
  fmn_browser_title_new = t;
}

#ifdef FMN_WASM_REACTOR
__attribute__((import_module("firmiana"), import_name("dom_patch"))) void fmn_host_dom_patch(const uint8_t *p, size_t n);
__attribute__((import_module("firmiana"), import_name("dom_step"))) void fmn_host_dom_step(int bits);
__attribute__((import_module("firmiana"), import_name("dom_title"))) void fmn_host_dom_title(const char *p, size_t n);
__attribute__((import_module("firmiana"), import_name("nav_href"))) int32_t fmn_host_nav_href(char *buf, size_t cap);
static void fmn_browser_host(const uint8_t *p, size_t n, int npatches) { (void)npatches; fmn_host_dom_patch(p, n); }
static void fmn_browser_host_title(fmn_ref t) { fmn_host_dom_title(FMN_STR(t)->data, (size_t)FMN_STR(t)->len); }
/* the page's location.href (Elm's _Browser_getUrl reads document.location.href) */
static FMN_UNUSED fmn_ref fmn_browser_href(void) {
  char b[512];
  int32_t n = fmn_host_nav_href(b, sizeof b);
  fmn_ref s;
  if (n < 0) n = 0;
  if ((size_t)n <= sizeof b) return fmn_str_new(b, (int64_t)n);
  {
    char *h = (char *)malloc((size_t)n);
    if (h == NULL) fmn_oom();
    n = fmn_host_nav_href(h, (size_t)n);
    s = fmn_str_new(h, (int64_t)(n < 0 ? 0 : n));
    free(h);
  }
  return s;
}
#else
static void fmn_browser_host_title(fmn_ref t) {
  const char *e = getenv("FMN_DOM_TRACE");
  if (e != NULL && e[0] == '1') fprintf(stderr, "dom title: %.*s\n", (int)FMN_STR(t)->len, FMN_STR(t)->data);
}
static char *fmn_browser_loc;                             /* natively: the page's location (FMN_LOCATION, pushUrl, replaceUrl) */
static size_t fmn_browser_loc_n;
static void fmn_browser_loc_set(const char *p, size_t n) {
  char *q = (char *)malloc(n + 1);
  if (q == NULL) fmn_oom();
  memcpy(q, p, n); q[n] = 0;
  free(fmn_browser_loc); fmn_browser_loc = q; fmn_browser_loc_n = n;
}
static void fmn_browser_loc_init(void) {
  const char *e;
  if (fmn_browser_loc != NULL) return;
  e = getenv("FMN_LOCATION");
  if (e == NULL || *e == 0) e = "http://localhost/";
  fmn_browser_loc_set(e, strlen(e));
}
static FMN_UNUSED fmn_ref fmn_browser_href(void) { fmn_browser_loc_init(); return fmn_str_new(fmn_browser_loc, (int64_t)fmn_browser_loc_n); }
/* pushUrl and replaceUrl natively: an absolute URL replaces the location, "/x" its path, "?x" and "#x" its query or fragment, anything
   else the last segment of its path (enough for the tests' URLs; the browser resolves them by the URL standard) */
static FMN_UNUSED void fmn_browser_loc_go(const char *u, size_t n) {
  const char *b, *s, *e;
  size_t keep;
  fmn_sb t;
  fmn_browser_loc_init();
  b = fmn_browser_loc;
  if (memchr(u, ':', n) != NULL) { fmn_browser_loc_set(u, n); return; }
  s = strstr(b, "://"); s = s != NULL ? strchr(s + 3, '/') : NULL;
  if (s == NULL) s = b + fmn_browser_loc_n;               /* the end of the origin */
  e = b + strcspn(b, "#");
  if (n > 0 && u[0] == '#') keep = (size_t)(e - b);
  else if (n > 0 && u[0] == '?') keep = strcspn(b, "?#");
  else if (n > 0 && u[0] == '/') keep = (size_t)(s - b);
  else { const char *q = b + strcspn(b, "?#"), *l = q; while (l > s && l[-1] != '/') l--; keep = (size_t)(l - b); }
  fmn_sb_init(&t);
  fmn_sb_putn(&t, b, (int64_t)keep);
  if (n > 0 && u[0] != '/' && u[0] != '?' && u[0] != '#' && (keep == 0 || b[keep - 1] != '/')) fmn_sb_puts(&t, "/");
  fmn_sb_putn(&t, u, (int64_t)n);
  fmn_browser_loc_set(t.p, (size_t)t.n);
  free(t.p);
}
static void fmn_browser_host(const uint8_t *p, size_t n, int npatches) {
  const char *t = getenv("FMN_DOM_TRACE");
  (void)p;
  if (t != NULL && t[0] == '1') fprintf(stderr, "dom frame %d: %d patches, %lu bytes\n", fmn_browser_frames, npatches, (unsigned long)n);
  fmn_vdev_frame_done();                                  /* DOM-c: no shim holds the buffer's ids */
}
#endif

/* R2 #3: a draw asked for while one runs (a DOM event fired synchronously by the host's patch, e.g. blur of a removed focused element,
   whose handler has stopPropagation) runs after it, against the tree that draw installed: never a diff of a half patched DOM */
static int fmn_browser_drawing, fmn_browser_redraw;
static void fmn_browser_draw(void) {
  if (fmn_browser_drawing) { fmn_browser_redraw = 1; return; }
  fmn_browser_drawing = 1;
  do {
    fmn_ref y = fmn_browser_view();
    size_t n;
    int np;
    uint8_t *buf;
    fmn_browser_redraw = 0;
    buf = fmn_vdom_diff_buffer(fmn_browser_curr, y, &n, &np);
    fmn_browser_frames++;
    fmn_browser_host(buf, n, np);
    free(buf);
    FMN_RC_DROP(fmn_browser_curr);
    fmn_browser_curr = y;
    if (fmn_browser_title_new != NULL) {                  /* DOM-d: Elm's (title !== doc.title) && (document.title = ...) */
      fmn_ref t = fmn_browser_title_new;
      fmn_browser_title_new = NULL;
      if (fmn_browser_title_last == NULL || !fmn_vdb_streq(fmn_browser_title_last, t)) fmn_browser_host_title(t);
      if (fmn_browser_title_last != NULL) FMN_RC_DROP(fmn_browser_title_last);
      fmn_browser_title_last = t;
    }
  } while (fmn_browser_redraw);
  fmn_browser_drawing = 0;
}
static FMN_UNUSED void fmn_browser_start(void) {
  if (fmn_browser_curr == NULL) {                         /* natively: <div></div> */
    static const uint32_t w[] = { 1, 0, 3, 0, 0 };
    size_t i = 0;
    fmn_browser_curr = fmn_vdb_virtual((const uint8_t *)"div", w, &i);
  }
  fmn_browser_draw();
}
/* Elm's stepper: isSync (an event with stopPropagation, DOM-c) draws at once and turns a pending frame request into an extra one
   (dom_step 2), else the shim asks for a frame (dom_step 1); the shim hears it at once (DOM-d) */
static FMN_UNUSED void fmn_browser_step(void) {
  int sync = fmn_browser_sync;
  fmn_browser_sync = 0;
#ifdef FMN_WASM_REACTOR
  if (sync) { fmn_browser_draw(); fmn_host_dom_step(2); }
  else fmn_host_dom_step(1);
#else
  (void)sync;
  fmn_browser_draw();                                     /* no animation frames natively: every update draws */
#endif
}
static FMN_UNUSED void fmn_browser_stop(void) {
#ifndef FMN_WASM_REACTOR
  const char *t = getenv("FMN_DOM_TRACE");
  if (t != NULL && t[0] == '1')
    fprintf(stderr, "dom kinds: redraw %ld facts %ld text %ld thunk %ld tagger %ld remove-last %ld append %ld remove %ld reorder %ld; lazy hit %ld miss %ld; moves %ld\n",
            fmn_vdb_kinds[0], fmn_vdb_kinds[1], fmn_vdb_kinds[2], fmn_vdb_kinds[3], fmn_vdb_kinds[4], fmn_vdb_kinds[5], fmn_vdb_kinds[6],
            fmn_vdb_kinds[7], fmn_vdb_kinds[8], fmn_vdb_lazy_hit, fmn_vdb_lazy_miss, fmn_vdb_moves);
#endif
  if (fmn_browser_curr != NULL) { FMN_RC_DROP(fmn_browser_curr); fmn_browser_curr = NULL; }
  if (fmn_browser_title_new != NULL) { FMN_RC_DROP(fmn_browser_title_new); fmn_browser_title_new = NULL; }       /* DOM-d */
  if (fmn_browser_title_last != NULL) { FMN_RC_DROP(fmn_browser_title_last); fmn_browser_title_last = NULL; }
#ifndef FMN_WASM_REACTOR
  free(fmn_browser_loc); fmn_browser_loc = NULL;
#endif
  fmn_vdev_stop();                                        /* DOM-c: the ids the shim still holds, a pending message */
}

#ifdef FMN_WASM_REACTOR
/* the shim's virtualized root before fmn_wasm_start: [nwords, words...] then the bytes (as the patch buffer's strings) */
__attribute__((export_name("fmn_wasm_dom_root"))) void fmn_wasm_dom_root(const uint8_t *p, size_t n) {
  uint32_t *w;
  size_t nw, i = 0, k;
  if (n < 4) return;
  nw = (size_t)p[0] | (size_t)p[1] << 8 | (size_t)p[2] << 16 | (size_t)p[3] << 24;
  w = (uint32_t *)fmn_vdb_xalloc(nw * 4);
  for (k = 0; k < nw; k++) w[k] = (uint32_t)p[4 * k] | (uint32_t)p[4 * k + 1] << 8 | (uint32_t)p[4 * k + 2] << 16 | (uint32_t)p[4 * k + 3] << 24;
  i = 1;
  if (fmn_browser_curr != NULL) FMN_RC_DROP(fmn_browser_curr);
  fmn_browser_curr = fmn_vdb_virtual(p + 4 * nw, w, &i);
  free(w);
}
/* DOM-d: the program's kind (0 sandbox or element: the shim's node; 1 document, 2 application: document.body), before fmn_wasm_start */
__attribute__((export_name("fmn_wasm_dom_kind"))) int fmn_wasm_dom_kind(void) { return fmn_browser_kind_of(); }
double fmn_wasm_next(void);
/* DOM-d, an application: popstate (Elm's key()), and a click on a link that the shim's divertHrefToApp listener took (its href) */
__attribute__((export_name("fmn_wasm_url_change"))) double fmn_wasm_url_change(void) {
  if (!fmn_wasm_enter("fmn_wasm_url_change: the program is not running")) return -2;     /* R2 #5 */
  if (fmn_browser_url_change_fn != NULL) fmn_browser_url_change_fn();
  fmn_wasm_leave();
  fflush(stdout);
  return fmn_wasm_next();
}
__attribute__((export_name("fmn_wasm_url_request"))) double fmn_wasm_url_request(const char *p, size_t n) {
  if (!fmn_wasm_enter("fmn_wasm_url_request: the program is not running")) return -2;     /* R2 #5 */
  if (fmn_browser_url_request_fn != NULL) fmn_browser_url_request_fn(fmn_str_new(p, (int64_t)n));
  fmn_wasm_leave();
  fflush(stdout);
  return fmn_wasm_next();
}
/* the animation frame: view, diff, and the patch import; the next delay (R2 #3: the shim runs it through call(), so an event that the
   patch fires runs nested as a call of its own and the timer is kept) */
__attribute__((export_name("fmn_wasm_frame"))) double fmn_wasm_frame(void) {
  if (!fmn_wasm_enter("fmn_wasm_frame: the program is not running")) return -2;     /* R2 #5 */
  if (fmn_browser_curr != NULL) fmn_browser_draw();
  fmn_wasm_leave();
  fflush(stdout);
  return fmn_wasm_next();
}
#endif
