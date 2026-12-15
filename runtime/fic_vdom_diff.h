/* DOM-b (docs/DOM-DESIGN.md section 6): the diff of elm/virtual-dom, the patch buffer, and the frames of a browser program.
   Needs runtime/fic_vdom.h; emitted only into browser programs (Browser.sandbox, Browser.element), whose generated C defines
   fic_browser_view (the view of the model slot) and calls fic_browser_start, fic_browser_step and fic_browser_stop.

   Diff. A port of _VirtualDom_diffHelp, diffNodes, diffFacts, diffKids, diffKeyedKids, insertNode and removeNode (elm/virtual-dom
   1.0.5 = 1.0.6 here): the same patch kinds, pushed in the same order, with the same keyed entries. Elm addresses a patch by the
   index of the old node in a depth first count (descendantsCount) and finds the DOM node by walking the old tree before applying
   anything (_VirtualDom_addDomNodes); here every patch carries the path of child positions to that node instead (the same walk:
   childNodes[j] at each level, a tagger and a thunk are the DOM node of their node), and the shim resolves all paths before it
   applies a patch. A thunk's sub-patches carry absolute paths too.
   One difference (KEYED-1, docs/notes/KEYED-1.md), only with duplicate keys: in Elm's keyed loop yNextKey and yNextNode are `var`s
   of the function, so at the last new child they still hold an earlier one's key and node; when the next old key equals that stale
   key, Elm keeps an old child that the view does not have. Here the last new child has no next one.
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
   Frames: fic_browser_start draws once (Elm's makeAnimator draws at init); on WASM a step tells the shim at once, as Elm's stepper
   runs (the import dom_step: 1 a frame wish, 2 a synchronous draw happened; DOM-d: so the animator's requestAnimationFrame comes
   before those of the step's commands, as in Elm), and the shim's requestAnimationFrame callback calls fic_wasm_frame (Elm's state
   machine is in the shim); natively every step draws at once (FIC_DOM_TRACE=1 prints a line per frame on stderr).
   DOM-d (docs/DOM-DESIGN.md section 8): Browser.document and Browser.application. The generated C gives the program's kind
   (fic_browser_kind_of: 0 sandbox or element, 1 document, 2 application; the shim takes over document.body for 1 and 2), sets the
   view's title (fic_browser_set_title), which goes to the host after the frame's patches when it changed, and for an application
   the two URL functions (Elm's key() and the divertHrefToApp listener's send). The page's location is the host's (natively
   FIC_LOCATION, else http://localhost/, changed by pushUrl and replaceUrl).
   DOM-c (runtime/fic_vdom_event.h, emitted after this file): handler ids and chain ids name objects that the id table keeps alive
   until the shim releases them (as Elm's listeners and eventNode objects keep their handler and taggers); events equal by Elm's
   _VirtualDom_equalEvents (decoders by _Json_equality) keep the listener and its old handler. */

static uint32_t fic_vdev_fact_id(fic_ref fact);
static uint32_t fic_vdev_chain_id(fic_ref tagger);
static int fic_vdev_event_same(fic_ref x, fic_ref y);
static void fic_vdev_frame_done(void);
static void fic_vdev_stop(void);

#define FIC_VDP_REDRAW 0
#define FIC_VDP_FACTS 1
#define FIC_VDP_TEXT 2
#define FIC_VDP_THUNK 3
#define FIC_VDP_TAGGER 4
#define FIC_VDP_REMOVE_LAST 5
#define FIC_VDP_APPEND 6
#define FIC_VDP_REMOVE 7
#define FIC_VDP_REORDER 8
#define FIC_VDE_INSERT 0
#define FIC_VDE_MOVE 1
#define FIC_VDE_REMOVE 2

/* the counts of the native trace (FIC_DOM_TRACE=1): patches by kind, lazy hits and misses, keyed moves */
static long fic_vdb_kinds[10], fic_vdb_lazy_hit, fic_vdb_lazy_miss, fic_vdb_moves;
static void *fic_vdb_xalloc(size_t n) { void *p = calloc(1, n != 0 ? n : 1); if (p == NULL) abort(); return p; }

/* ---- the patch tree of one frame (malloc'd, freed after encoding); vnodes and strings are borrowed from x and y ---- */
typedef struct fic_vdpatch fic_vdpatch;
typedef struct fic_vdplist { fic_vdpatch **a; int n, cap; } fic_vdplist;
typedef struct fic_vdentry { int tag; fic_ref vnode; int has_index; int64_t index; int32_t *path; int plen; fic_vdpatch *data; int id; } fic_vdentry;
typedef struct fic_vdins { int64_t index; int has_index; fic_vdentry *entry; } fic_vdins;
typedef struct fic_vdinsl { fic_vdins *a; int n, cap; } fic_vdinsl;

/* a facts diff: Elm's diff object, in JS order; an item is a property, a category (sub), or a category's entry */
enum { FIC_VDF_SET, FIC_VDF_REMOVE, FIC_VDF_EMPTY, FIC_VDF_NULL };
typedef struct fic_vdfitem { fic_ref key; int op; fic_ref val; fic_ref ns; int cat; struct fic_vdflist *sub; } fic_vdfitem;
typedef struct fic_vdflist { fic_vdfitem *a; int n, cap; int kind; } fic_vdflist;   /* kind: the category (FIC_VD_*), or -1 the top */

struct fic_vdpatch {
  int type; int32_t *path; int plen; int tdepth;   /* tdepth: the length of the innermost tagger's path, -1: none (DOM-c) */
  fic_ref node;                         /* REDRAW: y; TEXT: the string */
  fic_ref kids; int64_t len, diff;      /* APPEND: y's kids from len; REMOVE_LAST: length, diff */
  fic_vdflist *facts;                   /* FACTS */
  fic_vdplist sub;                      /* THUNK; REMOVE with data; REORDER: the local patches */
  int has_data; fic_vdentry *entry;     /* REMOVE */
  fic_vdinsl inserts, ends; int has_ends;   /* REORDER */
};

typedef struct fic_vdframe {
  int32_t *path; int plen, pcap;        /* the path of the node being diffed */
  int tdepth;                           /* DOM-c: the length of the path to the innermost tagger above it, -1 none */
  fic_vdentry **entries; int nentries, centries;
} fic_vdframe;

static void fic_vdb_path_push(fic_vdframe *f, int32_t i) {
  if (f->plen == f->pcap) { f->pcap = f->pcap ? 2 * f->pcap : 32; f->path = (int32_t *)realloc(f->path, (size_t)f->pcap * sizeof(int32_t)); if (f->path == NULL) abort(); }
  f->path[f->plen++] = i;
}
static int32_t *fic_vdb_path_copy(fic_vdframe *f, int *plen) {
  int32_t *p = (int32_t *)fic_vdb_xalloc((size_t)f->plen * sizeof(int32_t));
  if (f->plen) memcpy(p, f->path, (size_t)f->plen * sizeof(int32_t));
  *plen = f->plen;
  return p;
}
static fic_vdpatch *fic_vdb_push(fic_vdframe *f, fic_vdplist *l, int type) {     /* _VirtualDom_pushPatch at the current path */
  fic_vdpatch *p = (fic_vdpatch *)fic_vdb_xalloc(sizeof(fic_vdpatch));
  p->type = type;
  p->tdepth = f->tdepth;
  p->path = fic_vdb_path_copy(f, &p->plen);
  if (l->n == l->cap) { l->cap = l->cap ? 2 * l->cap : 8; l->a = (fic_vdpatch **)realloc(l->a, (size_t)l->cap * sizeof(fic_vdpatch *)); if (l->a == NULL) abort(); }
  l->a[l->n++] = p;
  return p;
}
static fic_vdentry *fic_vdb_entry(fic_vdframe *f, int tag, fic_ref vnode) {
  fic_vdentry *e = (fic_vdentry *)fic_vdb_xalloc(sizeof(fic_vdentry));
  e->tag = tag; e->vnode = vnode; e->id = f->nentries;
  if (f->nentries == f->centries) { f->centries = f->centries ? 2 * f->centries : 8; f->entries = (fic_vdentry **)realloc(f->entries, (size_t)f->centries * sizeof(fic_vdentry *)); if (f->entries == NULL) abort(); }
  f->entries[f->nentries++] = e;
  return e;
}
static void fic_vdb_ins(fic_vdinsl *l, int has_index, int64_t index, fic_vdentry *e) {
  if (l->n == l->cap) { l->cap = l->cap ? 2 * l->cap : 8; l->a = (fic_vdins *)realloc(l->a, (size_t)l->cap * sizeof(fic_vdins)); if (l->a == NULL) abort(); }
  l->a[l->n].index = index; l->a[l->n].has_index = has_index; l->a[l->n].entry = e; l->n++;
}
static void fic_vdb_flist_free(fic_vdflist *l) {
  int i;
  if (l == NULL) return;
  for (i = 0; i < l->n; i++) fic_vdb_flist_free(l->a[i].sub);
  free(l->a); free(l);
}
static void fic_vdb_plist_free(fic_vdplist *l) {
  int i;
  for (i = 0; i < l->n; i++) {
    fic_vdpatch *p = l->a[i];
    fic_vdb_plist_free(&p->sub);
    fic_vdb_flist_free(p->facts);
    free(p->inserts.a); free(p->ends.a); free(p->path); free(p);
  }
  free(l->a);
}

/* ---- equality as Elm's === on the values a diff compares ---- */
static int fic_vdb_streq(fic_ref a, fic_ref b) {
  return a == b || (FIC_STR(a)->len == FIC_STR(b)->len && memcmp(FIC_STR(a)->data, FIC_STR(b)->data, (size_t)FIC_STR(a)->len) == 0);
}
static int fic_vdb_same(fic_ref a, fic_ref b) {          /* functions, thunk arguments, taggers */
  if (a == b) return 1;
  if (a->tag != b->tag) return 0;
  if (a->tag == FIC_TAG_STRING) return fic_vdb_streq(a, b);
  /* DOM-c: a closure without captures is a static (immortal) object; nptr counts only the reference captures */
#ifndef FIC_MT
  if (a->tag == FIC_TAG_CLOSURE) return a->rc >= FIC_IMMORTAL / 2 && b->rc >= FIC_IMMORTAL / 2 && ((fic_clo *)a)->code == ((fic_clo *)b)->code;
#else
  if (a->tag == FIC_TAG_CLOSURE) return FIC_IS_STATIC(a) && FIC_IS_STATIC(b) && ((fic_clo *)a)->code == ((fic_clo *)b)->code;
#endif
  return 0;
}
static int fic_vdb_json_same(fic_ref a, fic_ref b) {     /* a property's Json value: JavaScript === */
  if (a == b) return a->tag != FIC_TAG_JFLOAT || ((fic_jfloat *)a)->d == ((fic_jfloat *)a)->d;
  if ((a->tag == FIC_TAG_JINT || a->tag == FIC_TAG_JFLOAT) && (b->tag == FIC_TAG_JINT || b->tag == FIC_TAG_JFLOAT)) {
    double x = a->tag == FIC_TAG_JINT ? (double)((fic_jint *)a)->i : ((fic_jfloat *)a)->d;
    double y = b->tag == FIC_TAG_JINT ? (double)((fic_jint *)b)->i : ((fic_jfloat *)b)->d;
    return x == y;
  }
  if (a->tag != b->tag) return 0;
  switch (a->tag) {
  case FIC_TAG_STRING: return fic_vdb_streq(a, b);
  case FIC_TAG_JBOOL: return ((fic_jbool *)a)->b == ((fic_jbool *)b)->b;
  case FIC_TAG_JNULL: return 1;
  default: return 0;
  }
}
/* the Handler of an EVENT fact (under its mapAttribute facts; the overlay's on wraps it in an EVH) */
static fic_ref fic_vdb_handler(fic_ref fact) {
  fic_ref h;
  while (fact->nptr == 3) fact = FIC_VD_FACT(fact)->value;
  h = FIC_VD_FACT(fact)->value;
  return h->tag == FIC_TAG_VD_EVH ? ((fic_vdom_evh *)h)->handler : h;
}
static int fic_vdb_event_same(fic_ref x, fic_ref y) { return fic_vdev_event_same(x, y); }   /* _VirtualDom_equalEvents (DOM-c) */

/* ---- _VirtualDom_diffFacts ---- */
static fic_vdflist *fic_vdb_flist(int kind) { fic_vdflist *l = (fic_vdflist *)fic_vdb_xalloc(sizeof(fic_vdflist)); l->kind = kind; return l; }
static fic_vdfitem *fic_vdb_fput(fic_vdflist **lp, int kind, fic_ref key) {     /* a new key (never present), at its JS place */
  fic_vdflist *l;
  int64_t ix = fic_json_index_key(key);
  int at, i;
  if (*lp == NULL) *lp = fic_vdb_flist(kind);
  l = *lp;
  if (l->n == l->cap) { l->cap = l->cap ? 2 * l->cap : 8; l->a = (fic_vdfitem *)realloc(l->a, (size_t)l->cap * sizeof(fic_vdfitem)); if (l->a == NULL) abort(); }
  at = l->n;
  if (ix >= 0) { at = 0; while (at < l->n && fic_json_index_key(l->a[at].key) >= 0 && fic_json_index_key(l->a[at].key) < ix) at++; }
  for (i = l->n; i > at; i--) l->a[i] = l->a[i - 1];
  l->n++;
  memset(&l->a[at], 0, sizeof(fic_vdfitem));
  l->a[at].key = key; l->a[at].cat = -1;
  return &l->a[at];
}
static int64_t fic_vdb_find(fic_ref keys, fic_ref key) {
  int64_t i, n = keys == NULL ? 0 : fic_ja_length(keys);
  for (i = 0; i < n; i++) if (fic_vdb_streq(fic_ja_data(keys)[i].p, key)) return i;
  return -1;
}
/* x, y: FACTS or MAP objects (y NULL: the empty object); category: -1 at the top, else the MAP's kind */
static fic_vdflist *fic_vdb_diff_facts(fic_ref x, fic_ref y, int category) {
  fic_vdflist *diff = NULL;
  fic_ref xk = ((fic_vdom_facts *)x)->keys, xv = ((fic_vdom_facts *)x)->vals;
  fic_ref yk = y ? ((fic_vdom_facts *)y)->keys : NULL, yv = y ? ((fic_vdom_facts *)y)->vals : NULL;
  int64_t i, n = fic_ja_length(xk), m = yk ? fic_ja_length(yk) : 0;
  for (i = 0; i < n; i++) {
    fic_ref key = fic_ja_data(xk)[i].p, xval = fic_ja_data(xv)[i].p, yval;
    int64_t j;
    if (category < 0 && xval->tag == FIC_TAG_VD_MAP) {
      int64_t k = fic_vdb_find(yk, key);
      fic_vdflist *sub = fic_vdb_diff_facts(xval, k >= 0 ? fic_ja_data(yv)[k].p : NULL, FIC_VD_MAPO(xval)->kind);
      if (sub != NULL) { fic_vdfitem *it = fic_vdb_fput(&diff, category, key); it->cat = FIC_VD_MAPO(xval)->kind; it->sub = sub; }
      continue;
    }
    j = fic_vdb_find(yk, key);
    if (j < 0) {                                         /* removed */
      fic_vdfitem *it = fic_vdb_fput(&diff, category, key);
      if (category < 0) it->op = xval->tag == FIC_TAG_STRING ? FIC_VDF_EMPTY : FIC_VDF_NULL;
      else if (category == FIC_VD_STYLE) it->op = FIC_VDF_EMPTY;
      else { it->op = FIC_VDF_REMOVE; if (category == FIC_VD_ATTR_NS) it->ns = ((fic_vdom_nsval *)xval)->ns; }
      continue;
    }
    yval = fic_ja_data(yv)[j].p;
    {
      int isVC = category < 0 && (fic_vdom_streq(key, "value") || fic_vdom_streq(key, "checked"));
      int same = category < 0 ? fic_vdb_json_same(xval, yval)
               : category == FIC_VD_STYLE || category == FIC_VD_ATTR ? fic_vdb_streq(xval, yval)
               : category == FIC_VD_ATTR_NS ? xval == yval : 0;
      if ((same && !isVC) || (category == FIC_VD_EVENT && fic_vdb_event_same(xval, yval))) continue;
    }
    { fic_vdfitem *it = fic_vdb_fput(&diff, category, key); it->op = FIC_VDF_SET; it->val = yval; }
  }
  for (i = 0; i < m; i++) {
    fic_ref key = fic_ja_data(yk)[i].p, yval = fic_ja_data(yv)[i].p;
    if (fic_vdb_find(xk, key) >= 0) continue;
    { fic_vdfitem *it = fic_vdb_fput(&diff, category, key);
      it->op = FIC_VDF_SET; it->val = yval;
      if (category < 0 && yval->tag == FIC_TAG_VD_MAP) it->cat = FIC_VD_MAPO(yval)->kind; }
  }
  return diff;
}

/* ---- _VirtualDom_diffHelp ---- */
static void fic_vdb_diff(fic_vdframe *f, fic_ref x, fic_ref y, fic_vdplist *patches);

static int fic_vdb_tagger_chain(fic_ref t, fic_ref *fs, int max, fic_ref *sub) {   /* the nested taggers and the node below them */
  int n = 0;
  while (t->tag == FIC_TAG_VD_TAGGER) { if (n < max) fs[n] = ((fic_vdom_tagger *)t)->tagger; n++; t = ((fic_vdom_tagger *)t)->node; }
  *sub = t;
  return n;
}
static int fic_vdb_thunk_same(fic_ref x, fic_ref y) {
  fic_vdom_thunk *a = FIC_VD_THUNK(x), *b = FIC_VD_THUNK(y);
  uint32_t i;
  int r = 0;
  if (a->nargs != b->nargs || !fic_vdb_same(a->func, b->func)) return 0;
  for (i = 0; i < a->nargs; i++) {
    if (a->codes[i] != b->codes[i]) return 0;
    if (a->codes[i] == 'p' || a->codes[i] == 's') {
      fic_ref p = a->refs[r], q = b->refs[r];
      r++;
      if (fic_vdb_same(p, q)) continue;
      if (a->codes[i] != 's' || p->tag != FIC_TAG_BOX || q->tag != FIC_TAG_BOX || p->nptr != q->nptr) return 0;
      {                                                   /* a record: field by field (the box's size is in words[i]) */
        int k;
        size_t size = (size_t)a->words[i].i, refs = sizeof(fic_hdr) + p->nptr * sizeof(fic_ref);
        for (k = 0; k < p->nptr; k++) if (!fic_vdb_same(((fic_ref *)(p + 1))[k], ((fic_ref *)(q + 1))[k])) return 0;
        if (size > refs && memcmp((char *)p + refs, (char *)q + refs, size - refs) != 0) return 0;
      }
    } else if (memcmp(&a->words[i], &b->words[i], sizeof(fic_word)) != 0) return 0;
  }
  return 1;
}

static void fic_vdb_diff_kids(fic_vdframe *f, fic_ref xp, fic_ref yp, fic_vdplist *patches) {
  fic_ref xk = FIC_VD_NODE(xp)->kids, yk = FIC_VD_NODE(yp)->kids;
  int64_t xLen = fic_ja_length(xk), yLen = fic_ja_length(yk), i, minLen;
  if (xLen > yLen) { fic_vdpatch *p = fic_vdb_push(f, patches, FIC_VDP_REMOVE_LAST); p->len = yLen; p->diff = xLen - yLen; }
  else if (xLen < yLen) { fic_vdpatch *p = fic_vdb_push(f, patches, FIC_VDP_APPEND); p->len = xLen; p->kids = yk; }
  minLen = xLen < yLen ? xLen : yLen;
  for (i = 0; i < minLen; i++) {
    fic_vdb_path_push(f, (int32_t)i);
    fic_vdb_diff(f, fic_ja_data(xk)[i].p, fic_ja_data(yk)[i].p, patches);
    f->plen--;
  }
}

/* the `changes` dictionary of one keyed diff: key bytes -> entry (open addressing) */
typedef struct fic_vdkey { char *k; size_t n; fic_vdentry *e; } fic_vdkey;
typedef struct fic_vdmap { fic_vdkey *a; size_t cap, n; } fic_vdmap;
static uint64_t fic_vdb_hash(const char *k, size_t n) { uint64_t h = 1469598103934665603ull; size_t i; for (i = 0; i < n; i++) { h ^= (unsigned char)k[i]; h *= 1099511628211ull; } return h; }
static fic_vdkey *fic_vdb_slot(fic_vdmap *m, const char *k, size_t n) {
  size_t i;
  if (2 * (m->n + 1) > m->cap) {
    fic_vdkey *old = m->a;
    size_t oc = m->cap, j;
    m->cap = m->cap ? 2 * m->cap : 64;
    m->a = (fic_vdkey *)fic_vdb_xalloc(m->cap * sizeof(fic_vdkey));
    for (j = 0; j < oc; j++) if (old[j].k != NULL) { fic_vdkey *s = fic_vdb_slot(m, old[j].k, old[j].n); *s = old[j]; }
    free(old);
  }
  for (i = (size_t)fic_vdb_hash(k, n) & (m->cap - 1); m->a[i].k != NULL; i = (i + 1) & (m->cap - 1))
    if (m->a[i].n == n && memcmp(m->a[i].k, k, n) == 0) return &m->a[i];
  return &m->a[i];
}
static fic_vdentry *fic_vdb_get(fic_vdmap *m, const char *k, size_t n) { fic_vdkey *s = fic_vdb_slot(m, k, n); return s->k != NULL ? s->e : NULL; }
static void fic_vdb_set(fic_vdmap *m, const char *k, size_t n, fic_vdentry *e) {
  fic_vdkey *s = fic_vdb_slot(m, k, n);
  if (s->k == NULL) { s->k = (char *)fic_vdb_xalloc(n + 1); memcpy(s->k, k, n); s->n = n; m->n++; }
  s->e = e;
}
static void fic_vdb_map_free(fic_vdmap *m) { size_t i; for (i = 0; i < m->cap; i++) free(m->a[i].k); free(m->a); }
#define FIC_VDB_POSTFIX "_elmW6BL"

/* _VirtualDom_insertNode; key (k, n) */
static void fic_vdb_insert(fic_vdframe *f, fic_vdmap *changes, const char *k, size_t n, fic_ref vnode, int has_index, int64_t yIndex, fic_vdinsl *inserts) {
  fic_vdentry *e = fic_vdb_get(changes, k, n);
  if (e == NULL) {
    e = fic_vdb_entry(f, FIC_VDE_INSERT, vnode);
    e->has_index = has_index; e->index = yIndex;
    fic_vdb_ins(inserts, has_index, yIndex, e);
    fic_vdb_set(changes, k, n, e);
    return;
  }
  if (e->tag == FIC_VDE_REMOVE) {
    int32_t *saved = f->path; int splen = f->plen, spcap = f->pcap;
    fic_vdpatch *rm = e->data;
    fic_vdb_ins(inserts, has_index, yIndex, e);
    e->tag = FIC_VDE_MOVE;
    /* the sub-patches are diffed at the removed node's place */
    f->path = (int32_t *)fic_vdb_xalloc((size_t)(e->plen + 1) * sizeof(int32_t)); f->pcap = e->plen + 1; f->plen = e->plen;
    if (e->plen) memcpy(f->path, e->path, (size_t)e->plen * sizeof(int32_t));
    fic_vdb_diff(f, e->vnode, vnode, &rm->sub);
    free(f->path); f->path = saved; f->plen = splen; f->pcap = spcap;
    e->has_index = has_index; e->index = yIndex;
    rm->has_data = 1; rm->entry = e;
    return;
  }
  {                                                       /* a duplicate key */
    char *k2 = (char *)fic_vdb_xalloc(n + sizeof(FIC_VDB_POSTFIX));
    memcpy(k2, k, n); memcpy(k2 + n, FIC_VDB_POSTFIX, sizeof(FIC_VDB_POSTFIX) - 1);
    fic_vdb_insert(f, changes, k2, n + sizeof(FIC_VDB_POSTFIX) - 1, vnode, has_index, yIndex, inserts);
    free(k2);
  }
}
/* _VirtualDom_removeNode at the current path */
static void fic_vdb_remove(fic_vdframe *f, fic_vdmap *changes, fic_vdplist *local, const char *k, size_t n, fic_ref vnode) {
  fic_vdentry *e = fic_vdb_get(changes, k, n);
  if (e == NULL) {
    fic_vdpatch *p = fic_vdb_push(f, local, FIC_VDP_REMOVE);
    e = fic_vdb_entry(f, FIC_VDE_REMOVE, vnode);
    e->path = fic_vdb_path_copy(f, &e->plen);
    e->data = p;
    fic_vdb_set(changes, k, n, e);
    return;
  }
  if (e->tag == FIC_VDE_INSERT) {
    fic_vdplist sub = { NULL, 0, 0 };
    fic_vdpatch *p;
    e->tag = FIC_VDE_MOVE;
    fic_vdb_diff(f, vnode, e->vnode, &sub);
    p = fic_vdb_push(f, local, FIC_VDP_REMOVE);
    p->has_data = 1; p->entry = e; p->sub = sub;
    return;
  }
  {
    char *k2 = (char *)fic_vdb_xalloc(n + sizeof(FIC_VDB_POSTFIX));
    memcpy(k2, k, n); memcpy(k2 + n, FIC_VDB_POSTFIX, sizeof(FIC_VDB_POSTFIX) - 1);
    fic_vdb_remove(f, changes, local, k2, n + sizeof(FIC_VDB_POSTFIX) - 1, vnode);
    free(k2);
  }
}
#define FIC_VDB_KEY(ks, i) FIC_STR(fic_ja_data(ks)[i].p)->data, (size_t)FIC_STR(fic_ja_data(ks)[i].p)->len

static void fic_vdb_diff_keyed(fic_vdframe *f, fic_ref xp, fic_ref yp, fic_vdplist *patches) {
  fic_vdplist local = { NULL, 0, 0 };
  fic_vdmap changes = { NULL, 0, 0 };
  fic_vdinsl inserts = { NULL, 0, 0 }, ends = { NULL, 0, 0 };
  int hasEnds = 0;
  fic_ref xkids = FIC_VD_NODE(xp)->kids, ykids = FIC_VD_NODE(yp)->kids, xkeys = FIC_VD_NODE(xp)->keys, ykeys = FIC_VD_NODE(yp)->keys;
  int64_t xLen = fic_ja_length(xkids), yLen = fic_ja_length(ykids), xIndex = 0, yIndex = 0;
#define XN(i) fic_ja_data(xkids)[i].p
#define YN(i) fic_ja_data(ykids)[i].p
#define AT(i, stmt) do { fic_vdb_path_push(f, (int32_t)(i)); stmt; f->plen--; } while (0)
  while (xIndex < xLen && yIndex < yLen) {
    fic_ref xKey = fic_ja_data(xkeys)[xIndex].p, yKey = fic_ja_data(ykeys)[yIndex].p;
    int hasXNext = xIndex + 1 < xLen, hasYNext = yIndex + 1 < yLen, newMatch = 0, oldMatch = 0;
    if (fic_vdb_streq(xKey, yKey)) {
      AT(xIndex, fic_vdb_diff(f, XN(xIndex), YN(yIndex), &local));
      xIndex++; yIndex++;
      continue;
    }
    if (hasXNext) oldMatch = fic_vdb_streq(yKey, fic_ja_data(xkeys)[xIndex + 1].p);
    if (hasYNext) newMatch = fic_vdb_streq(xKey, fic_ja_data(ykeys)[yIndex + 1].p);
    if (newMatch && oldMatch) {                           /* swap x and y */
      AT(xIndex, fic_vdb_diff(f, XN(xIndex), YN(yIndex + 1), &local));
      fic_vdb_insert(f, &changes, FIC_VDB_KEY(xkeys, xIndex), YN(yIndex), 1, yIndex, &inserts);
      AT(xIndex + 1, fic_vdb_remove(f, &changes, &local, FIC_VDB_KEY(xkeys, xIndex), XN(xIndex + 1)));
      xIndex += 2; yIndex += 2;
      continue;
    }
    if (newMatch) {                                       /* insert y */
      fic_vdb_insert(f, &changes, FIC_VDB_KEY(ykeys, yIndex), YN(yIndex), 1, yIndex, &inserts);
      AT(xIndex, fic_vdb_diff(f, XN(xIndex), YN(yIndex + 1), &local));
      xIndex += 1; yIndex += 2;
      continue;
    }
    if (oldMatch) {                                       /* remove x */
      AT(xIndex, fic_vdb_remove(f, &changes, &local, FIC_VDB_KEY(xkeys, xIndex), XN(xIndex)));
      AT(xIndex + 1, fic_vdb_diff(f, XN(xIndex + 1), YN(yIndex), &local));
      xIndex += 2; yIndex += 1;
      continue;
    }
    if (hasXNext && hasYNext && fic_vdb_streq(fic_ja_data(xkeys)[xIndex + 1].p, fic_ja_data(ykeys)[yIndex + 1].p)) {   /* remove x, insert y */
      AT(xIndex, fic_vdb_remove(f, &changes, &local, FIC_VDB_KEY(xkeys, xIndex), XN(xIndex)));
      fic_vdb_insert(f, &changes, FIC_VDB_KEY(ykeys, yIndex), YN(yIndex), 1, yIndex, &inserts);
      AT(xIndex + 1, fic_vdb_diff(f, XN(xIndex + 1), YN(yIndex + 1), &local));
      xIndex += 2; yIndex += 2;
      continue;
    }
    break;
  }
  while (xIndex < xLen) {
    AT(xIndex, fic_vdb_remove(f, &changes, &local, FIC_VDB_KEY(xkeys, xIndex), XN(xIndex)));
    xIndex++;
  }
  while (yIndex < yLen) {
    hasEnds = 1;
    fic_vdb_insert(f, &changes, FIC_VDB_KEY(ykeys, yIndex), YN(yIndex), 0, 0, &ends);
    yIndex++;
  }
#undef XN
#undef YN
#undef AT
  if (local.n > 0 || inserts.n > 0 || hasEnds) {
    fic_vdpatch *p = fic_vdb_push(f, patches, FIC_VDP_REORDER);
    p->sub = local; p->inserts = inserts; p->ends = ends; p->has_ends = hasEnds;
  } else { free(local.a); free(inserts.a); free(ends.a); }
  fic_vdb_map_free(&changes);
}

static void fic_vdb_diff(fic_vdframe *f, fic_ref x, fic_ref y, fic_vdplist *patches) {
  unsigned xt, yt;
  int dekeyed = 0;
  if (x == y) return;
  xt = x->tag; yt = y->tag;
  if (xt != yt) {
    if (xt == FIC_TAG_VD_NODE && yt == FIC_TAG_VD_KEYED) { dekeyed = 1; yt = FIC_TAG_VD_NODE; }     /* _VirtualDom_dekey */
    else { fic_vdb_push(f, patches, FIC_VDP_REDRAW)->node = y; return; }
  }
  switch (yt) {
  case FIC_TAG_VD_THUNK: {
    fic_vdom_thunk *ty = FIC_VD_THUNK(y);
    fic_vdplist sub = { NULL, 0, 0 };
    fic_ref xn = fic_vdom_force(x);
    if (fic_vdb_thunk_same(x, y)) {
      fic_ref old = ty->node;
      fic_vdb_lazy_hit++;
      FIC_RC_DUP(xn);
      ty->node = xn;
      if (old != (fic_ref)&fic_nul0) FIC_RC_DROP(old);
      return;
    }
    fic_vdb_lazy_miss++;
    fic_vdb_diff(f, xn, fic_vdom_force(y), &sub);
    if (sub.n > 0) fic_vdb_push(f, patches, FIC_VDP_THUNK)->sub = sub;
    else free(sub.a);
    return; }
  case FIC_TAG_VD_TAGGER: {
    fic_ref xf[64], yf[64], xs, ys;
    int nx = fic_vdb_tagger_chain(x, xf, 64, &xs), ny = fic_vdb_tagger_chain(y, yf, 64, &ys), nesting = nx > 1 || ny > 1, i, same = 1, td;
    if (nesting && nx != ny) { fic_vdb_push(f, patches, FIC_VDP_REDRAW)->node = y; return; }
    if (nx > 64) same = 0;
    for (i = 0; i < nx && i < 64 && same; i++) same = fic_vdb_same(xf[i], yf[i]);
    if (!same) fic_vdb_push(f, patches, FIC_VDP_TAGGER)->node = y;
    td = f->tdepth; f->tdepth = f->plen;              /* below the taggers: their DOM node's elm_event_node_ref */
    fic_vdb_diff(f, xs, ys, patches);
    f->tdepth = td;
    return; }
  case FIC_TAG_VD_TEXT:
    if (!fic_vdb_streq(((fic_vdom_text_o *)x)->text, ((fic_vdom_text_o *)y)->text)) fic_vdb_push(f, patches, FIC_VDP_TEXT)->node = ((fic_vdom_text_o *)y)->text;
    return;
  case FIC_TAG_VD_NODE:
  case FIC_TAG_VD_KEYED: {
    fic_vdom_node_o *a = FIC_VD_NODE(x), *b = FIC_VD_NODE(y);
    fic_vdflist *fd;
    if (!fic_vdb_streq(a->tag, b->tag) || !fic_vdb_streq(a->ns, b->ns)) { fic_vdb_push(f, patches, FIC_VDP_REDRAW)->node = y; return; }
    fd = fic_vdb_diff_facts(a->facts, b->facts, -1);
    if (fd != NULL) fic_vdb_push(f, patches, FIC_VDP_FACTS)->facts = fd;
    if (yt == FIC_TAG_VD_KEYED && !dekeyed) fic_vdb_diff_keyed(f, x, y, patches);
    else fic_vdb_diff_kids(f, x, y, patches);
    return; }
  default:
    return;                                               /* CUSTOM: never built on the C path */
  }
}

/* ---- the buffer ---- */
typedef struct fic_vdbuf { uint32_t *w; size_t nw, cw; char *b; size_t nb, cb; } fic_vdbuf;
static void fic_vdb_w(fic_vdbuf *o, uint32_t v) {
  if (o->nw == o->cw) { o->cw = o->cw ? 2 * o->cw : 256; o->w = (uint32_t *)realloc(o->w, o->cw * sizeof(uint32_t)); if (o->w == NULL) abort(); }
  o->w[o->nw++] = v;
}
static void fic_vdb_bytes(fic_vdbuf *o, const char *p, size_t n) {
  fic_vdb_w(o, (uint32_t)o->nb); fic_vdb_w(o, (uint32_t)n);
  if (o->nb + n > o->cb) { while (o->nb + n > o->cb) o->cb = o->cb ? 2 * o->cb : 1024; o->b = (char *)realloc(o->b, o->cb); if (o->b == NULL) abort(); }
  if (n) memcpy(o->b + o->nb, p, n);
  o->nb += n;
}
static void fic_vdb_str(fic_vdbuf *o, fic_ref s) { fic_vdb_bytes(o, FIC_STR(s)->data, (size_t)FIC_STR(s)->len); }
static void fic_vdb_cstr(fic_vdbuf *o, const char *s) { fic_vdb_bytes(o, s, strlen(s)); }

static void fic_vdb_prop(fic_vdbuf *o, fic_ref v) {
  switch (v->tag) {
  case FIC_TAG_STRING: fic_vdb_w(o, 0); fic_vdb_str(o, v); break;
  case FIC_TAG_JINT: case FIC_TAG_JFLOAT: {
    double d = v->tag == FIC_TAG_JINT ? (double)((fic_jint *)v)->i : ((fic_jfloat *)v)->d;
    uint64_t u; memcpy(&u, &d, 8);
    fic_vdb_w(o, 1); fic_vdb_w(o, (uint32_t)u); fic_vdb_w(o, (uint32_t)(u >> 32)); break; }
  case FIC_TAG_JBOOL: fic_vdb_w(o, 2); fic_vdb_w(o, ((fic_jbool *)v)->b ? 1u : 0u); break;
  case FIC_TAG_JNULL: fic_vdb_w(o, 3); break;
  default: { fic_ref t = fic_json_encode(0, v); fic_vdb_w(o, 4); fic_vdb_str(o, t); FIC_RC_DROP(t); break; }
  }
}
static int fic_vdb_handler_tag(fic_ref fact) { return (int)fic_vdb_handler(fact)->tag; }
/* one entry of a category: value v (NULL: removed) */
static void fic_vdb_cat_item(fic_vdbuf *o, int kind, fic_ref key, fic_ref v, fic_ref ns, int op) {
  fic_vdb_w(o, (uint32_t)kind); fic_vdb_str(o, key);
  switch (kind) {
  case FIC_VD_EVENT:
    if (op == FIC_VDF_SET) { fic_vdb_w(o, (uint32_t)fic_vdb_handler_tag(v)); fic_vdb_w(o, fic_vdev_fact_id(v)); } else fic_vdb_w(o, 255u);
    break;
  case FIC_VD_STYLE: if (op == FIC_VDF_SET) fic_vdb_str(o, v); else fic_vdb_cstr(o, ""); break;
  case FIC_VD_ATTR: fic_vdb_w(o, op == FIC_VDF_SET); if (op == FIC_VDF_SET) fic_vdb_str(o, v); break;
  default:                                              /* ATTR_NS */
    if (op == FIC_VDF_SET) { fic_vdb_str(o, ((fic_vdom_nsval *)v)->ns); fic_vdb_w(o, 1); fic_vdb_str(o, ((fic_vdom_nsval *)v)->value); }
    else { fic_vdb_str(o, ns); fic_vdb_w(o, 0); }
    break;
  }
}
static void fic_vdb_map_items(fic_vdbuf *o, fic_ref map, uint32_t *count) {
  fic_ref k = FIC_VD_MAPO(map)->keys, v = FIC_VD_MAPO(map)->vals;
  int64_t i, n = fic_ja_length(k);
  for (i = 0; i < n; i++) { fic_vdb_cat_item(o, FIC_VD_MAPO(map)->kind, fic_ja_data(k)[i].p, fic_ja_data(v)[i].p, NULL, FIC_VDF_SET); (*count)++; }
}
static void fic_vdb_facts_all(fic_vdbuf *o, fic_ref facts) {     /* every fact (render) */
  size_t at = o->nw;
  uint32_t count = 0;
  fic_ref k = ((fic_vdom_facts *)facts)->keys, v = ((fic_vdom_facts *)facts)->vals;
  int64_t i, n = fic_ja_length(k);
  fic_vdb_w(o, 0);
  for (i = 0; i < n; i++) {
    fic_ref val = fic_ja_data(v)[i].p;
    if (val->tag == FIC_TAG_VD_MAP) fic_vdb_map_items(o, val, &count);
    else { fic_vdb_w(o, FIC_VD_PROP); fic_vdb_str(o, fic_ja_data(k)[i].p); fic_vdb_prop(o, val); count++; }
  }
  o->w[at] = count;
}
static void fic_vdb_facts_diff(fic_vdbuf *o, fic_vdflist *d) {
  size_t at = o->nw;
  uint32_t count = 0;
  int i, j;
  fic_vdb_w(o, 0);
  for (i = 0; i < d->n; i++) {
    fic_vdfitem *it = &d->a[i];
    if (it->sub != NULL) {
      for (j = 0; j < it->sub->n; j++) { fic_vdfitem *s = &it->sub->a[j]; fic_vdb_cat_item(o, it->cat, s->key, s->val, s->ns, s->op); count++; }
    } else if (it->cat >= 0) fic_vdb_map_items(o, it->val, &count);       /* a category new in y: all of it */
    else {
      fic_vdb_w(o, FIC_VD_PROP); fic_vdb_str(o, it->key);
      if (it->op == FIC_VDF_SET) fic_vdb_prop(o, it->val);
      else if (it->op == FIC_VDF_EMPTY) { fic_vdb_w(o, 0); fic_vdb_cstr(o, ""); }
      else fic_vdb_w(o, 3);
      count++;
    }
  }
  o->w[at] = count;
}
static void fic_vdb_vnode(fic_vdbuf *o, fic_ref n) {
  while (n->tag == FIC_TAG_VD_THUNK) n = fic_vdom_force(n);
  switch (n->tag) {
  case FIC_TAG_VD_TEXT: fic_vdb_w(o, 0); fic_vdb_str(o, ((fic_vdom_text_o *)n)->text); break;
  case FIC_TAG_VD_TAGGER: {
    fic_ref sub = n;
    while (sub->tag == FIC_TAG_VD_TAGGER) sub = ((fic_vdom_tagger *)sub)->node;
    fic_vdb_w(o, 2); fic_vdb_w(o, fic_vdev_chain_id(n)); fic_vdb_vnode(o, sub);
    break; }
  default: {
    fic_vdom_node_o *e = FIC_VD_NODE(n);
    int64_t i, k = fic_ja_length(e->kids);
    fic_vdb_w(o, 1); fic_vdb_str(o, e->tag); fic_vdb_str(o, e->ns);
    fic_vdb_facts_all(o, e->facts);
    fic_vdb_w(o, (uint32_t)k);
    for (i = 0; i < k; i++) fic_vdb_vnode(o, fic_ja_data(e->kids)[i].p);
    break; }
  }
}
static void fic_vdb_patches(fic_vdbuf *o, fic_vdplist *l) {
  int i, k;
  fic_vdb_w(o, (uint32_t)l->n);
  for (i = 0; i < l->n; i++) {
    fic_vdpatch *p = l->a[i];
    fic_vdb_kinds[p->type]++;
    fic_vdb_w(o, (uint32_t)p->type); fic_vdb_w(o, (uint32_t)p->plen);
    for (k = 0; k < p->plen; k++) fic_vdb_w(o, (uint32_t)p->path[k]);
    fic_vdb_w(o, (uint32_t)(p->tdepth + 1));
    switch (p->type) {
    case FIC_VDP_REDRAW: fic_vdb_vnode(o, p->node); break;
    case FIC_VDP_FACTS: fic_vdb_facts_diff(o, p->facts); break;
    case FIC_VDP_TEXT: fic_vdb_str(o, p->node); break;
    case FIC_VDP_THUNK: fic_vdb_patches(o, &p->sub); break;
    case FIC_VDP_TAGGER: fic_vdb_w(o, fic_vdev_chain_id(p->node)); break;
    case FIC_VDP_REMOVE_LAST: fic_vdb_w(o, (uint32_t)p->len); fic_vdb_w(o, (uint32_t)p->diff); break;
    case FIC_VDP_APPEND: {
      int64_t j, n = fic_ja_length(p->kids);
      fic_vdb_w(o, (uint32_t)p->len); fic_vdb_w(o, (uint32_t)(n - p->len));
      for (j = p->len; j < n; j++) fic_vdb_vnode(o, fic_ja_data(p->kids)[j].p);
      break; }
    case FIC_VDP_REMOVE:
      fic_vdb_w(o, (uint32_t)p->has_data);
      if (p->has_data) { fic_vdb_w(o, (uint32_t)p->entry->id); fic_vdb_patches(o, &p->sub); }
      break;
    default:                                              /* REORDER */
      fic_vdb_patches(o, &p->sub);
      fic_vdb_w(o, (uint32_t)p->inserts.n);
      for (k = 0; k < p->inserts.n; k++) { fic_vdb_w(o, (uint32_t)p->inserts.a[k].index); fic_vdb_w(o, (uint32_t)p->inserts.a[k].entry->id); }
      fic_vdb_w(o, (uint32_t)p->has_ends);
      fic_vdb_w(o, (uint32_t)p->ends.n);
      for (k = 0; k < p->ends.n; k++) fic_vdb_w(o, (uint32_t)p->ends.a[k].entry->id);
      break;
    }
  }
}
/* the frame's patches of x -> y as one buffer (malloc'd; *len bytes); *npatches: the number at the top */
static uint8_t *fic_vdom_diff_buffer(fic_ref x, fic_ref y, size_t *len, int *npatches) {
  fic_vdframe f;
  fic_vdplist top = { NULL, 0, 0 };
  fic_vdbuf o;
  uint8_t *out;
  int i;
  memset(&f, 0, sizeof f); memset(&o, 0, sizeof o);
  f.tdepth = -1;
  fic_vdb_diff(&f, x, y, &top);
  fic_vdb_w(&o, 0x31424446u); fic_vdb_w(&o, 0);
  fic_vdb_w(&o, (uint32_t)f.nentries);
  for (i = 0; i < f.nentries; i++) {
    fic_vdentry *e = f.entries[i];
    if (e->tag == FIC_VDE_MOVE) fic_vdb_moves++;
    fic_vdb_w(&o, (uint32_t)e->tag); fic_vdb_w(&o, (uint32_t)e->has_index); fic_vdb_w(&o, (uint32_t)e->index);
    if (e->tag == FIC_VDE_INSERT) fic_vdb_vnode(&o, e->vnode);
  }
  fic_vdb_patches(&o, &top);
  o.w[1] = (uint32_t)o.nw;
  *npatches = top.n;
  *len = o.nw * 4 + o.nb;
  out = (uint8_t *)fic_vdb_xalloc(*len);
  for (i = 0; (size_t)i < o.nw; i++) { uint32_t v = o.w[i]; out[4 * i] = (uint8_t)v; out[4 * i + 1] = (uint8_t)(v >> 8); out[4 * i + 2] = (uint8_t)(v >> 16); out[4 * i + 3] = (uint8_t)(v >> 24); }
  if (o.nb) memcpy(out + o.nw * 4, o.b, o.nb);
  free(o.w); free(o.b);
  fic_vdb_plist_free(&top);
  for (i = 0; i < f.nentries; i++) { free(f.entries[i]->path); free(f.entries[i]); }
  free(f.entries); free(f.path);
  return out;
}

/* ---- the root: Elm's _VirtualDom_virtualize of the program's DOM node (WASM: given by the shim; natively an empty div) ---- */
static fic_ref fic_vdb_mkstr(const uint8_t *bytes, const uint32_t *w, size_t *i) { fic_ref s = fic_str_new((const char *)bytes + w[*i], (int64_t)w[*i + 1]); *i += 2; return s; }
static fic_ref fic_vdb_virtual(const uint8_t *bytes, const uint32_t *w, size_t *i) {
  uint32_t kind = w[(*i)++];
  if (kind == 0) { fic_ref s = fic_vdb_mkstr(bytes, w, i), t = fic_vdom_text(s); FIC_RC_DROP(s); return t; }
  {
    fic_vdom_node_o *o = (fic_vdom_node_o *)fic_alloc(sizeof(fic_vdom_node_o), FIC_TAG_VD_NODE, 4);
    fic_vdom_facts *fs = (fic_vdom_facts *)fic_alloc(sizeof(fic_vdom_facts), FIC_TAG_VD_FACTS, 2);
    uint32_t na, nk, j;
    int64_t desc = 0;
    o->tag = fic_vdb_mkstr(bytes, w, i);
    o->ns = fic_vdom_sstr_ref(0);
    o->keys = NULL;
    na = w[(*i)++];
    fs->keys = fic_ja_new(na ? 1 : 0, FIC_TAG_VEC_REF);
    fs->vals = fic_ja_new(na ? 1 : 0, FIC_TAG_VEC_REF);
    if (na) {
      fic_vdom_map_o *mp = (fic_vdom_map_o *)fic_alloc(sizeof(fic_vdom_map_o), FIC_TAG_VD_MAP, 2);
      fic_vdom_om m = { NULL, NULL, 0, 0 };
      for (j = 0; j < na; j++) { fic_ref k = fic_vdb_mkstr(bytes, w, i), v = fic_vdb_mkstr(bytes, w, i); fic_vdom_om_put(&m, k, v); FIC_RC_DROP(k); }
      fic_vdom_om_arrays(&m, &mp->keys, &mp->vals);
      mp->kind = FIC_VD_ATTR;
      fic_ja_data(fs->keys)[0].p = fic_vdom_sstr_ref(1 + FIC_VD_ATTR);
      fic_ja_data(fs->vals)[0].p = &mp->h;
    }
    o->facts = &fs->h;
    nk = w[(*i)++];
    o->kids = fic_ja_new(nk, FIC_TAG_VEC_REF);
    for (j = 0; j < nk; j++) { fic_ref k = fic_vdb_virtual(bytes, w, i); fic_ja_data(o->kids)[j].p = k; desc += fic_vdom_desc_of(k); }
    o->desc = desc + nk;
    return &o->h;
  }
}

/* ---- the frames of a browser program ---- */
static fic_ref fic_browser_view(void);                    /* the generated C: view of the model slot (owned result) */
static FIC_UNUSED int fic_browser_kind_of(void);          /* DOM-d, the generated C: 0 sandbox or element, 1 document, 2 application */
static fic_ref fic_browser_curr;                          /* the node drawn last (Elm's currNode) */
static int fic_browser_frames;
static int fic_browser_sync;                              /* DOM-c: the next step is Elm's stepper with isSync (stopPropagation) */
static fic_ref fic_browser_title_new, fic_browser_title_last;   /* DOM-d: the title of the view being drawn, and the one set last */
static FIC_UNUSED void (*fic_browser_url_change_fn)(void);           /* DOM-d, an application: Elm's key() (onUrlChange of the location) */
static FIC_UNUSED void (*fic_browser_url_request_fn)(fic_ref href);  /* DOM-d, an application: the link's send (onUrlRequest; href consumed) */

/* DOM-d: the view of a document gives its title (consumed) before its body is diffed */
static FIC_UNUSED void fic_browser_set_title(fic_ref t) {
  if (fic_browser_title_new != NULL) FIC_RC_DROP(fic_browser_title_new);
  fic_browser_title_new = t;
}

#ifdef FIC_WASM_REACTOR
__attribute__((import_module("ficus"), import_name("dom_patch"))) void fic_host_dom_patch(const uint8_t *p, size_t n);
__attribute__((import_module("ficus"), import_name("dom_step"))) void fic_host_dom_step(int bits);
__attribute__((import_module("ficus"), import_name("dom_title"))) void fic_host_dom_title(const char *p, size_t n);
__attribute__((import_module("ficus"), import_name("nav_href"))) int32_t fic_host_nav_href(char *buf, size_t cap);
static void fic_browser_host(const uint8_t *p, size_t n, int npatches) { (void)npatches; fic_host_dom_patch(p, n); }
static void fic_browser_host_title(fic_ref t) { fic_host_dom_title(FIC_STR(t)->data, (size_t)FIC_STR(t)->len); }
/* the page's location.href (Elm's _Browser_getUrl reads document.location.href) */
static FIC_UNUSED fic_ref fic_browser_href(void) {
  char b[512];
  int32_t n = fic_host_nav_href(b, sizeof b);
  fic_ref s;
  if (n < 0) n = 0;
  if ((size_t)n <= sizeof b) return fic_str_new(b, (int64_t)n);
  {
    char *h = (char *)malloc((size_t)n);
    if (h == NULL) abort();
    n = fic_host_nav_href(h, (size_t)n);
    s = fic_str_new(h, (int64_t)(n < 0 ? 0 : n));
    free(h);
  }
  return s;
}
#else
static void fic_browser_host_title(fic_ref t) {
  const char *e = getenv("FIC_DOM_TRACE");
  if (e != NULL && e[0] == '1') fprintf(stderr, "dom title: %.*s\n", (int)FIC_STR(t)->len, FIC_STR(t)->data);
}
static char *fic_browser_loc;                             /* natively: the page's location (FIC_LOCATION, pushUrl, replaceUrl) */
static size_t fic_browser_loc_n;
static void fic_browser_loc_set(const char *p, size_t n) {
  char *q = (char *)malloc(n + 1);
  if (q == NULL) abort();
  memcpy(q, p, n); q[n] = 0;
  free(fic_browser_loc); fic_browser_loc = q; fic_browser_loc_n = n;
}
static void fic_browser_loc_init(void) {
  const char *e;
  if (fic_browser_loc != NULL) return;
  e = getenv("FIC_LOCATION");
  if (e == NULL || *e == 0) e = "http://localhost/";
  fic_browser_loc_set(e, strlen(e));
}
static FIC_UNUSED fic_ref fic_browser_href(void) { fic_browser_loc_init(); return fic_str_new(fic_browser_loc, (int64_t)fic_browser_loc_n); }
/* pushUrl and replaceUrl natively: an absolute URL replaces the location, "/x" its path, "?x" and "#x" its query or fragment, anything
   else the last segment of its path (enough for the tests' URLs; the browser resolves them by the URL standard) */
static FIC_UNUSED void fic_browser_loc_go(const char *u, size_t n) {
  const char *b, *s, *e;
  size_t keep;
  fic_sb t;
  fic_browser_loc_init();
  b = fic_browser_loc;
  if (memchr(u, ':', n) != NULL) { fic_browser_loc_set(u, n); return; }
  s = strstr(b, "://"); s = s != NULL ? strchr(s + 3, '/') : NULL;
  if (s == NULL) s = b + fic_browser_loc_n;               /* the end of the origin */
  e = b + strcspn(b, "#");
  if (n > 0 && u[0] == '#') keep = (size_t)(e - b);
  else if (n > 0 && u[0] == '?') keep = strcspn(b, "?#");
  else if (n > 0 && u[0] == '/') keep = (size_t)(s - b);
  else { const char *q = b + strcspn(b, "?#"), *l = q; while (l > s && l[-1] != '/') l--; keep = (size_t)(l - b); }
  fic_sb_init(&t);
  fic_sb_putn(&t, b, (int64_t)keep);
  if (n > 0 && u[0] != '/' && u[0] != '?' && u[0] != '#' && (keep == 0 || b[keep - 1] != '/')) fic_sb_puts(&t, "/");
  fic_sb_putn(&t, u, (int64_t)n);
  fic_browser_loc_set(t.p, (size_t)t.n);
  free(t.p);
}
static void fic_browser_host(const uint8_t *p, size_t n, int npatches) {
  const char *t = getenv("FIC_DOM_TRACE");
  (void)p;
  if (t != NULL && t[0] == '1') fprintf(stderr, "dom frame %d: %d patches, %lu bytes\n", fic_browser_frames, npatches, (unsigned long)n);
  fic_vdev_frame_done();                                  /* DOM-c: no shim holds the buffer's ids */
}
#endif

/* R2 #3: a draw asked for while one runs (a DOM event fired synchronously by the host's patch, e.g. blur of a removed focused element,
   whose handler has stopPropagation) runs after it, against the tree that draw installed: never a diff of a half patched DOM */
static int fic_browser_drawing, fic_browser_redraw;
static void fic_browser_draw(void) {
  if (fic_browser_drawing) { fic_browser_redraw = 1; return; }
  fic_browser_drawing = 1;
  do {
    fic_ref y = fic_browser_view();
    size_t n;
    int np;
    uint8_t *buf;
    fic_browser_redraw = 0;
    buf = fic_vdom_diff_buffer(fic_browser_curr, y, &n, &np);
    fic_browser_frames++;
    fic_browser_host(buf, n, np);
    free(buf);
    FIC_RC_DROP(fic_browser_curr);
    fic_browser_curr = y;
    if (fic_browser_title_new != NULL) {                  /* DOM-d: Elm's (title !== doc.title) && (document.title = ...) */
      fic_ref t = fic_browser_title_new;
      fic_browser_title_new = NULL;
      if (fic_browser_title_last == NULL || !fic_vdb_streq(fic_browser_title_last, t)) fic_browser_host_title(t);
      if (fic_browser_title_last != NULL) FIC_RC_DROP(fic_browser_title_last);
      fic_browser_title_last = t;
    }
  } while (fic_browser_redraw);
  fic_browser_drawing = 0;
}
static FIC_UNUSED void fic_browser_start(void) {
  if (fic_browser_curr == NULL) {                         /* natively: <div></div> */
    static const uint32_t w[] = { 1, 0, 3, 0, 0 };
    size_t i = 0;
    fic_browser_curr = fic_vdb_virtual((const uint8_t *)"div", w, &i);
  }
  fic_browser_draw();
}
/* Elm's stepper: isSync (an event with stopPropagation, DOM-c) draws at once and turns a pending frame request into an extra one
   (dom_step 2), else the shim asks for a frame (dom_step 1); the shim hears it at once (DOM-d) */
static FIC_UNUSED void fic_browser_step(void) {
  int sync = fic_browser_sync;
  fic_browser_sync = 0;
#ifdef FIC_WASM_REACTOR
  if (sync) { fic_browser_draw(); fic_host_dom_step(2); }
  else fic_host_dom_step(1);
#else
  (void)sync;
  fic_browser_draw();                                     /* no animation frames natively: every update draws */
#endif
}
static FIC_UNUSED void fic_browser_stop(void) {
#ifndef FIC_WASM_REACTOR
  const char *t = getenv("FIC_DOM_TRACE");
  if (t != NULL && t[0] == '1')
    fprintf(stderr, "dom kinds: redraw %ld facts %ld text %ld thunk %ld tagger %ld remove-last %ld append %ld remove %ld reorder %ld; lazy hit %ld miss %ld; moves %ld\n",
            fic_vdb_kinds[0], fic_vdb_kinds[1], fic_vdb_kinds[2], fic_vdb_kinds[3], fic_vdb_kinds[4], fic_vdb_kinds[5], fic_vdb_kinds[6],
            fic_vdb_kinds[7], fic_vdb_kinds[8], fic_vdb_lazy_hit, fic_vdb_lazy_miss, fic_vdb_moves);
#endif
  if (fic_browser_curr != NULL) { FIC_RC_DROP(fic_browser_curr); fic_browser_curr = NULL; }
  if (fic_browser_title_new != NULL) { FIC_RC_DROP(fic_browser_title_new); fic_browser_title_new = NULL; }       /* DOM-d */
  if (fic_browser_title_last != NULL) { FIC_RC_DROP(fic_browser_title_last); fic_browser_title_last = NULL; }
#ifndef FIC_WASM_REACTOR
  free(fic_browser_loc); fic_browser_loc = NULL;
#endif
  fic_vdev_stop();                                        /* DOM-c: the ids the shim still holds, a pending message */
}

#ifdef FIC_WASM_REACTOR
/* the shim's virtualized root before fic_wasm_start: [nwords, words...] then the bytes (as the patch buffer's strings) */
__attribute__((export_name("fic_wasm_dom_root"))) void fic_wasm_dom_root(const uint8_t *p, size_t n) {
  uint32_t *w;
  size_t nw, i = 0, k;
  if (n < 4) return;
  nw = (size_t)p[0] | (size_t)p[1] << 8 | (size_t)p[2] << 16 | (size_t)p[3] << 24;
  w = (uint32_t *)fic_vdb_xalloc(nw * 4);
  for (k = 0; k < nw; k++) w[k] = (uint32_t)p[4 * k] | (uint32_t)p[4 * k + 1] << 8 | (uint32_t)p[4 * k + 2] << 16 | (uint32_t)p[4 * k + 3] << 24;
  i = 1;
  if (fic_browser_curr != NULL) FIC_RC_DROP(fic_browser_curr);
  fic_browser_curr = fic_vdb_virtual(p + 4 * nw, w, &i);
  free(w);
}
/* DOM-d: the program's kind (0 sandbox or element: the shim's node; 1 document, 2 application: document.body), before fic_wasm_start */
__attribute__((export_name("fic_wasm_dom_kind"))) int fic_wasm_dom_kind(void) { return fic_browser_kind_of(); }
double fic_wasm_next(void);
/* DOM-d, an application: popstate (Elm's key()), and a click on a link that the shim's divertHrefToApp listener took (its href) */
__attribute__((export_name("fic_wasm_url_change"))) double fic_wasm_url_change(void) {
  if (!fic_wasm_enter("fic_wasm_url_change: the program is not running")) return -2;     /* R2 #5 */
  if (fic_browser_url_change_fn != NULL) fic_browser_url_change_fn();
  fic_wasm_leave();
  fflush(stdout);
  return fic_wasm_next();
}
__attribute__((export_name("fic_wasm_url_request"))) double fic_wasm_url_request(const char *p, size_t n) {
  if (!fic_wasm_enter("fic_wasm_url_request: the program is not running")) return -2;     /* R2 #5 */
  if (fic_browser_url_request_fn != NULL) fic_browser_url_request_fn(fic_str_new(p, (int64_t)n));
  fic_wasm_leave();
  fflush(stdout);
  return fic_wasm_next();
}
/* the animation frame: view, diff, and the patch import; the next delay (R2 #3: the shim runs it through call(), so an event that the
   patch fires runs nested as a call of its own and the timer is kept) */
__attribute__((export_name("fic_wasm_frame"))) double fic_wasm_frame(void) {
  if (!fic_wasm_enter("fic_wasm_frame: the program is not running")) return -2;     /* R2 #5 */
  if (fic_browser_curr != NULL) fic_browser_draw();
  fic_wasm_leave();
  fflush(stdout);
  return fic_wasm_next();
}
#endif
