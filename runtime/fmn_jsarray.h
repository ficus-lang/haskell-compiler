/* The primitives of Elm.JsArray (elm/core's Elm.Kernel.JsArray): the arrays that the Elm code of Array.elm builds
   its tree of. Every element is a fmn_word (the class of the element is the caller's business: the generator
   converts with fmn_w_* and the word selectors); the object is the vector of fmnrt.h with 8 byte elements,
   tag FMN_TAG_VEC_REF when the elements are references and FMN_TAG_VEC_RAW otherwise (the generic drop and the
   later reference counting find the references by that tag).
   Arrays are values. Without counts (no -DFMN_RC) every operation that changes an array makes a copy, like the JavaScript kernel;
   in a counted program `set` and `push` update a unique array in place (S6, see fmn_ja_set below).
   Ownership in a counted program (-DFMN_RC; the signatures are in Firmiana.Mono.Kernel): an array is BORROWED unless the signature
   says it is consumed (`set` and `push` consume their array and the element they store, `singleton` its element); the result is
   owned; the elements of a REF vector each hold a count, so a copy dups them, a function that gets an element from a borrowed array
   gives the callee its own count, and `get` returns a borrowed element (the generated code adds the count).
   Emitted after the closure runtime, only into programs that use it. */

static void fmn_ja_dup_elems(fmn_ref a, int64_t from, int64_t to) {
#ifdef FMN_RC
  int64_t i;
  if (a->tag == FMN_TAG_VEC_REF) for (i = from; i < to; i++) fmn_dup(((fmn_word *)FMN_VEC(a)->data)[i].p);
#else
  (void)a; (void)from; (void)to;
#endif
}

static fmn_word *fmn_ja_data(fmn_ref a) { return (fmn_word *)FMN_VEC(a)->data; }
static int64_t fmn_ja_length(fmn_ref a) { return FMN_VEC(a)->len; }

static fmn_ref fmn_ja_new(int64_t n, uint16_t tag) {
  fmn_ref v = fmn_vec_new(n < 1 ? 1 : n, sizeof(fmn_word), tag);
  FMN_VEC(v)->len = n;
  return v;
}

static fmn_ref fmn_ja_empty(uint16_t tag) { return fmn_ja_new(0, tag); }

static fmn_ref fmn_ja_singleton(uint16_t tag, fmn_word x) {
  fmn_ref r = fmn_ja_new(1, tag);
  fmn_ja_data(r)[0] = x;
  return r;
}

/* initialize size offset f: f is Int -> a (no reference argument) */
static fmn_ref fmn_ja_initialize(uint16_t tag, int64_t size, int64_t offset, fmn_ref f) {
  int64_t i;
  fmn_ref r = fmn_ja_new(size < 0 ? 0 : size, tag);
  for (i = 0; i < FMN_VEC(r)->len; i++) fmn_ja_data(r)[i] = fmn_ap1(f, 0u, fmn_w_i(offset + i));
  return r;
}

/* out of range reads give a zero word (JavaScript: undefined; Array.elm never asks) */
static fmn_word fmn_ja_get(int64_t i, fmn_ref a) {
  fmn_word z;
  if (i >= 0 && i < FMN_VEC(a)->len) return fmn_ja_data(a)[i];
  z.i = 0;
  return z;
}

/* S6, take (Firmiana.Mono.Rc `takeCall`): the element at i as an OWNED value; the array is borrowed. The compiler uses it only where the
   one later use of the array is `set` at the same index. A unique array gives up its element (no count is touched) and holds a
   placeholder there, the static empty list with a count, which the set overwrites and drops; a shared array gives a counted copy. */
static fmn_word fmn_ja_take(int64_t i, fmn_ref a) {
  fmn_word w;
  if (i < 0 || i >= FMN_VEC(a)->len) { w.p = fmn_nil(); return w; }      /* unreachable from Array.elm */
  w = fmn_ja_data(a)[i];
#ifdef FMN_RC
#ifndef FMN_MT
  if (a->rc == 1) fmn_ja_data(a)[i].p = fmn_nil();
#else
  if (FMN_RC_READ(a) == 1) fmn_ja_data(a)[i].p = fmn_nil();
#endif
  else fmn_dup(w.p);
#endif
  return w;
}

/* S6 (STAGE4-PLAN 5.4, docs/STAGE4-S6.md): in a counted program `set` and `push` update the array IN PLACE when it is unique (count 1:
   the caller gave up the only reference), and copy otherwise. For `set` the generated code has the test and the write inline
   (FMN_JA_SET_RAW, FMN_JA_SET_REF below: the checked update) and calls fmn_ja_set only when the array is shared or the index is out of
   range; the function repeats the test, so it is correct for every caller. Without -DFMN_RC nothing is counted and every update copies. */
#define FMN_JA_DATA(a) ((fmn_word *)FMN_VEC(a)->data)
/* the fast path of the checked update: the array is unique and the index is in range */
#ifndef FMN_MT
#define FMN_JA_UNIQUE_AT(a, i) ((a)->rc == 1 && (uint64_t)(i) < (uint64_t)FMN_VEC(a)->len)
#else
#define FMN_JA_UNIQUE_AT(a, i) (FMN_RC_READ((a)) == 1 && (uint64_t)(i) < (uint64_t)FMN_VEC(a)->len)
#endif
/* the same when the compiler knows that the array is unique (the elisions of docs/STAGE4-S6.md; not generated yet) */
#define FMN_JA_IN_RANGE(a, i) ((uint64_t)(i) < (uint64_t)FMN_VEC(a)->len)

static fmn_ref fmn_ja_set(int64_t i, fmn_word x, fmn_ref a) {
  int64_t n = FMN_VEC(a)->len;
  fmn_ref r;
  if (i < 0 || i >= n) { if (a->tag == FMN_TAG_VEC_REF) FMN_RC_DROP(x.p); return a; }   /* unreachable from Array.elm */
#ifdef FMN_RC
#ifndef FMN_MT
  if (a->rc == 1) {                                 /* unique: in place; the element that was there loses its count */
#else
  if (FMN_RC_READ(a) == 1) {                                 /* unique: in place; the element that was there loses its count */
#endif
    fmn_word old = fmn_ja_data(a)[i];
    fmn_ja_data(a)[i] = x;
    if (a->tag == FMN_TAG_VEC_REF) fmn_drop(old.p);
    FMN_STAT(fmn_n_inplace++);
    return a;
  }
#endif
  FMN_STAT(fmn_n_copied++);
  r = fmn_ja_new(n, a->tag);
  memcpy(fmn_ja_data(r), fmn_ja_data(a), (size_t)n * sizeof(fmn_word));
  fmn_ja_dup_elems(r, 0, i);
  fmn_ja_dup_elems(r, i + 1, n);
  fmn_ja_data(r)[i] = x;
  FMN_RC_DROP(a);
  return r;
}

/* push: in place when the array is unique and has room; a unique array without room moves into a larger one (capacity doubles, at
   least 4: an Array.elm tail goes 4, 8, 16, 32); a shared array is copied with room for exactly one more */
static fmn_ref fmn_ja_push(fmn_word x, fmn_ref a) {
  int64_t n = FMN_VEC(a)->len;
  fmn_ref r;
#ifdef FMN_RC
#ifndef FMN_MT
  if (a->rc == 1) {
#else
  if (FMN_RC_READ(a) == 1) {
#endif
    if (n < FMN_VEC(a)->cap) { fmn_ja_data(a)[n] = x; FMN_VEC(a)->len = n + 1; FMN_STAT(fmn_n_inplace++); return a; }
    r = fmn_vec_new(n < 4 ? 4 : 2 * n, sizeof(fmn_word), a->tag);
    memcpy(fmn_ja_data(r), fmn_ja_data(a), (size_t)n * sizeof(fmn_word));
    fmn_ja_data(r)[n] = x;
    FMN_VEC(r)->len = n + 1;
    fmn_free_obj(a);                               /* the elements moved: only the shell is freed */
    FMN_STAT(fmn_n_copied++);
    return r;
  }
#endif
  FMN_STAT(fmn_n_copied++);
  r = fmn_ja_new(n + 1, a->tag);
  memcpy(fmn_ja_data(r), fmn_ja_data(a), (size_t)n * sizeof(fmn_word));
  fmn_ja_dup_elems(r, 0, n);
  fmn_ja_data(r)[n] = x;
  FMN_RC_DROP(a);
  return r;
}

/* the function of foldl and foldr is a -> b -> b; fmask has bit 0 set when a is a reference and bit 1 when b is */
static fmn_word fmn_ja_foldl(fmn_ref f, unsigned fmask, fmn_word acc, fmn_ref a) {
  int64_t i;
  for (i = 0; i < FMN_VEC(a)->len; i++) { if (fmask & 1u) FMN_RC_DUP(fmn_ja_data(a)[i].p); acc = fmn_ap2(f, fmask, fmn_ja_data(a)[i], acc); }
  return acc;
}

static fmn_word fmn_ja_foldr(fmn_ref f, unsigned fmask, fmn_word acc, fmn_ref a) {
  int64_t i;
  for (i = FMN_VEC(a)->len - 1; i >= 0; i--) { if (fmask & 1u) FMN_RC_DUP(fmn_ja_data(a)[i].p); acc = fmn_ap2(f, fmask, fmn_ja_data(a)[i], acc); }
  return acc;
}

/* map: f is a -> b, fmask bit 0 set when a is a reference; tag is the tag of the result */
static fmn_ref fmn_ja_map(uint16_t tag, fmn_ref f, unsigned fmask, fmn_ref a) {
  int64_t i, n = FMN_VEC(a)->len;
  fmn_ref r = fmn_ja_new(n, tag);
  for (i = 0; i < n; i++) { if (fmask & 1u) FMN_RC_DUP(fmn_ja_data(a)[i].p); fmn_ja_data(r)[i] = fmn_ap1(f, fmask, fmn_ja_data(a)[i]); }
  return r;
}

/* indexedMap: f is Int -> a -> b, fmask bit 1 set when a is a reference */
static fmn_ref fmn_ja_indexedmap(uint16_t tag, fmn_ref f, unsigned fmask, int64_t offset, fmn_ref a) {
  int64_t i, n = FMN_VEC(a)->len;
  fmn_ref r = fmn_ja_new(n, tag);
  for (i = 0; i < n; i++) { if (fmask & 2u) FMN_RC_DUP(fmn_ja_data(a)[i].p); fmn_ja_data(r)[i] = fmn_ap2(f, fmask, fmn_w_i(offset + i), fmn_ja_data(a)[i]); }
  return r;
}

/* JavaScript's array.slice(from, to): negative indices count from the end, both are clamped */
static fmn_ref fmn_ja_slice(int64_t from, int64_t to, fmn_ref a) {
  int64_t n = FMN_VEC(a)->len;
  fmn_ref r;
  if (from < 0) { from += n; if (from < 0) from = 0; } else if (from > n) from = n;
  if (to < 0) { to += n; if (to < 0) to = 0; } else if (to > n) to = n;
  if (to < from) to = from;
  r = fmn_ja_new(to - from, a->tag);
  if (to > from) memcpy(fmn_ja_data(r), fmn_ja_data(a) + from, (size_t)(to - from) * sizeof(fmn_word));
  fmn_ja_dup_elems(r, 0, to - from);
  return r;
}

/* appendN n dest source: dest followed by as many elements of source as fit below n */
static fmn_ref fmn_ja_appendn(int64_t n, fmn_ref dest, fmn_ref source) {
  int64_t dl = FMN_VEC(dest)->len, sl = FMN_VEC(source)->len, k = n - dl;
  fmn_ref r;
  if (k > sl) k = sl;
  if (k < 0) k = 0;                              /* (JavaScript would make a shorter array: not reachable from Array.elm) */
  r = fmn_ja_new(dl + k, dest->tag);
  memcpy(fmn_ja_data(r), fmn_ja_data(dest), (size_t)dl * sizeof(fmn_word));
  if (k > 0) memcpy(fmn_ja_data(r) + dl, fmn_ja_data(source), (size_t)k * sizeof(fmn_word));
  fmn_ja_dup_elems(r, 0, dl + k);
  return r;
}
