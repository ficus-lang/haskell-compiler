/* fmn_vector.h -- the Vector of the language (V1; decisions D1 to D8 of 12 Nov; docs/STAGE4-V1.md). Needs fmn_rt.h, which defines
   the object (fmn_vector), its descriptor (fmn_vdesc), the tag FMN_TAG_VECTOR and the drop. Emitted only into programs that use it.

   The object: { header, esize, len, cap, desc, elements }. The elements are stored FLAT, `esize` bytes each, in the C type of the
   element's class (decision D4):
     RAW   Int, Float, Char, Bool (one byte for now) and structs of those: desc is NULL, nothing is counted per element;
     REF   a single reference: desc lists the one offset 0 (fmn_vd_ref below);
     MAP   a struct (record or tuple) that contains references: desc lists the offsets of its reference words (the pointer map; the
           generator makes one static descriptor per struct type), and the drop and the copy walk exactly those.
   A vector is an immutable VALUE (D3). In a counted program (-DFMN_RC) an update is done IN PLACE when the vector is unique (count 1)
   and copies the whole vector otherwise; `push` on a unique vector without room moves into one of twice the capacity (amortized
   constant time). Without counts every update copies (the oracle build).

   The generated code has the fast paths INLINE (Firmiana.Mono.CGen, `vectorCall`): a read is `FMN_VECTOR_AT(v, T, i)`, and the checked
   update is `if (FMN_VECTOR_UNIQUE_AT(v, i)) <write> else v = fmn_vector_set(...)`. The functions below are the slow paths; each
   repeats every test, so it is correct for any caller. The two planned elisions of the count test (docs/STAGE4-S6.md section 2) only
   replace FMN_VECTOR_UNIQUE_AT by FMN_VECTOR_IN_RANGE(FMN_CHECK_UNIQUE(v), i) in the generated code: nothing here changes.

   Ownership (the signatures are in Firmiana.Mono.Kernel): `set`, `swap`, `push` consume their vector, `set` and `push` also the element
   they store (passed by address; the references in it are moved); `append` consumes its first vector and borrows the second; `slice`
   consumes its vector (in place when it is unique); a read gives a borrowed element (the generated code adds the counts), a take moves the element out of a unique vector.

   Diagnostic (decision D3): every update that copies because the vector is shared counts in `vec_copy` of the FMN_STATS line, and
   with the environment variable FMN_WARN_COPY=1 the first such copy prints one line on stderr with the operation and the function
   that made it. Growth of a unique vector is not such a copy. */
#ifndef FMN_VECTOR_H
#define FMN_VECTOR_H

#include <stddef.h>

#define FMN_VECTOR_LEN(v)            (FMN_VECTOR(v)->len)
#define FMN_VECTOR_AT(v, T, i)       (((T *)(void *)FMN_VECTOR(v)->data)[i])
#define FMN_VECTOR_IN_RANGE(v, i)    ((uint64_t)(i) < (uint64_t)FMN_VECTOR(v)->len)
/* the fast path of the checked update: the vector is unique and the index is in range */
#ifndef FMN_MT
#define FMN_VECTOR_UNIQUE_AT(v, i)   ((v)->rc == 1 && FMN_VECTOR_IN_RANGE(v, i))
#else
#define FMN_VECTOR_UNIQUE_AT(v, i)   (FMN_RC_EXCL(v) && FMN_VECTOR_IN_RANGE(v, i))       /* MT: the exclusive rule */
#endif
/* the fast path of push: unique and room for one more */
#define FMN_VECTOR_ROOM(v)           (FMN_VECTOR(v)->len < FMN_VECTOR(v)->cap)
#ifndef FMN_MT
#define FMN_VECTOR_UNIQUE_ROOM(v)    ((v)->rc == 1 && FMN_VECTOR_ROOM(v))
#else
#define FMN_VECTOR_UNIQUE_ROOM(v)    (FMN_RC_EXCL(v) && FMN_VECTOR_ROOM(v))
#endif
/* H22-8: the vector has one owner (the test of the consuming views of runtime/fmn_vector_view.h; the rule of fmn_vector_own) */
#ifndef FMN_MT
#define FMN_VECTOR_SOLE(v)           ((v)->rc == 1)
#else
#define FMN_VECTOR_SOLE(v)           FMN_RC_EXCL(v)
#endif

/* a read at an index that the Elm code has tested (`Vector.get`); with -DFMN_CHECK the runtime tests it again */
#ifdef FMN_CHECK
static inline int64_t fmn_vector_checked(fmn_ref v, int64_t i) {
  if (!FMN_VECTOR_IN_RANGE(v, i)) { fprintf(stderr, "FMN_CHECK: vector index %lld out of range (length %lld)\n", (long long)i, (long long)FMN_VECTOR(v)->len); abort(); }
  return i;
}
#  define FMN_VECTOR_GET(v, T, i)    FMN_VECTOR_AT(v, T, fmn_vector_checked((v), (i)))
#else
#  define FMN_VECTOR_GET(v, T, i)    FMN_VECTOR_AT(v, T, i)
#endif

/* the descriptor of a vector of single references */
static const uint16_t fmn_vd_ref_off[1] = { 0 };
static const fmn_vdesc fmn_vd_ref FMN_UNUSED = { 1u, fmn_vd_ref_off };

/* a new vector with room for `cap` elements and none in it */
static fmn_ref fmn_vector_new(int64_t cap, uint32_t esize, const fmn_vdesc *desc) {
  fmn_vector *v;
  if (cap < 0) cap = 0;
  if (esize == 0 || (uint64_t)cap > (uint64_t)(SIZE_MAX / 2 - sizeof(fmn_vector)) / esize) fmn_oom();
  v = (fmn_vector *)fmn_alloc(FMN_VECTOR_BYTES(cap, esize), FMN_TAG_VECTOR, desc != NULL ? 1 : 0);      /* H22-8: data padded to 8 bytes */
  v->esize = esize; v->spare = 0; v->len = 0; v->cap = cap; v->desc = desc;
  return &v->h;
}

static inline unsigned char *fmn_vector_elem(fmn_ref v, int64_t i) { return FMN_VECTOR(v)->data + (size_t)i * FMN_VECTOR(v)->esize; }

/* a count for every reference of the elements from..to-1 (they are now held twice) */
static void fmn_vector_dup_range(fmn_ref v, int64_t from, int64_t to) {
#ifdef FMN_RC
  const fmn_vdesc *d = FMN_VECTOR(v)->desc;
  if (d != NULL) {
    unsigned char *e = fmn_vector_elem(v, from);
    int64_t i;
    uint32_t k;
    for (i = from; i < to; i++, e += FMN_VECTOR(v)->esize)
      for (k = 0; k < d->nref; k++) fmn_dup(*(fmn_ref *)(void *)(e + d->off[k]));
  }
#else
  (void)v; (void)from; (void)to;
#endif
}

/* the references of one element (at `e`) lose their counts */
static void fmn_vector_drop_elem(const fmn_vdesc *d, const unsigned char *e) {
#ifdef FMN_RC
  if (d != NULL) { uint32_t k; for (k = 0; k < d->nref; k++) fmn_drop(*(fmn_ref const *)(const void *)(e + d->off[k])); }
#else
  (void)d; (void)e;
#endif
}

/* a copy of the BORROWED vector v with room for `cap` elements (at least its length); the copy holds its own counts */
static fmn_ref fmn_vector_copy(fmn_ref v, int64_t cap) {
  int64_t n = FMN_VECTOR(v)->len;
  fmn_ref r = fmn_vector_new(cap < n ? n : cap, FMN_VECTOR(v)->esize, FMN_VECTOR(v)->desc);
  if (n > 0) memcpy(FMN_VECTOR(r)->data, FMN_VECTOR(v)->data, (size_t)n * FMN_VECTOR(v)->esize);
  FMN_VECTOR(r)->len = n;
  fmn_vector_dup_range(r, 0, n);
  return r;
}

#ifdef FMN_RC
/* decision D3: an update copies because its vector is shared */
static int fmn_warn_copy_state;                         /* 0 not asked yet, 1 report the next one, 2 nothing (more) to report */
static void fmn_vector_shared(const char *op, fmn_ref v, const char *where) {
  FMN_STAT(fmn_n_vcopy++);
#ifndef FMN_MT
  if (fmn_warn_copy_state == 0) {
    const char *e = getenv("FMN_WARN_COPY");
    fmn_warn_copy_state = (e != NULL && e[0] == '1' && e[1] == 0) ? 1 : 2;
  }
  if (fmn_warn_copy_state == 1) {
    fmn_warn_copy_state = 2;
#else
  int st = __atomic_load_n(&fmn_warn_copy_state, __ATOMIC_RELAXED), one = 1;       /* T1c-3 M3: any worker may copy first */
  if (st == 0) {
    const char *e = getenv("FMN_WARN_COPY");
    int zero = 0;
    st = (e != NULL && e[0] == '1' && e[1] == 0) ? 1 : 2;
    if (!__atomic_compare_exchange_n(&fmn_warn_copy_state, &zero, st, 0, __ATOMIC_RELAXED, __ATOMIC_RELAXED)) st = zero;
  }
  if (st == 1 && __atomic_compare_exchange_n(&fmn_warn_copy_state, &one, 2, 0, __ATOMIC_RELAXED, __ATOMIC_RELAXED)) {
#endif
    fprintf(stderr, "FMN_WARN_COPY: Vector.%s copies a shared vector of %lld elements (%u references to it) in %s; later copies are not reported\n",
#ifndef FMN_MT
            op, (long long)FMN_VECTOR(v)->len, (unsigned)v->rc, where != NULL ? where : "?");
#else
            op, (long long)FMN_VECTOR(v)->len, (unsigned)FMN_RC_READ(v), where != NULL ? where : "?");
#endif
  }
}
/* HOIST-1 (Firmiana.Mono.Hoist): the test of the count lifted out of a self tail loop. The loop owns the vector and never shares it, so the
   count of 1 is a loop invariant: it is tested once, at the entry of the loop, and a shared vector is copied there (as its first update
   would have copied it; the capacity is kept for the pushes); the updates inside the loop write without a test. */
static fmn_ref fmn_vector_own(fmn_ref v, const char *where) {
  fmn_ref r;
#ifndef FMN_MT
  if (v->rc == 1) return v;
#else
  if (FMN_RC_EXCL(v)) return v;          /* MT: the exclusive rule at HOIST's entry, one atomic load per loop entry */
#endif
  fmn_vector_shared("update (at the entry of a loop)", v, where);
  FMN_STAT(fmn_n_copied++);
  r = fmn_vector_copy(v, FMN_VECTOR(v)->cap);
  FMN_RC_DROP(v);
  return r;
}
#endif

/* the capacity a vector of n elements grows to */
static inline int64_t fmn_vector_grown(int64_t n) { return n < 4 ? 4 : 2 * n; }

/* RT-PERF1: the capacity of the copy that a push onto a SHARED vector of n elements makes: n + 1 rounded up to a multiple of 4. Doubling
   (fmn_vector_grown) gave every level of a persistent use its own block size, and the pool never reuses a block of one size for another
   (nqueens_functional: peak 805 MB, with this 249). The copy is unique, so the pushes after it still double: linear in all. */
static inline int64_t fmn_vector_shared_cap(int64_t n) { return (n + 4) & ~(int64_t)3; }

/* a unique vector moves into a new one with room for `cap` (the elements are moved: no counts; the old shell is freed) */
#ifdef FMN_RC
static fmn_ref fmn_vector_move(fmn_ref v, int64_t cap) {
  int64_t n = FMN_VECTOR(v)->len;
  fmn_ref r = fmn_vector_new(cap, FMN_VECTOR(v)->esize, FMN_VECTOR(v)->desc);
  if (n > 0) memcpy(FMN_VECTOR(r)->data, FMN_VECTOR(v)->data, (size_t)n * FMN_VECTOR(v)->esize);
  FMN_VECTOR(r)->len = n;
  fmn_free_obj(v);
  return r;
}

/* GROWTH of a unique vector (push, append) to room for `cap` >= len elements. A block from malloc (class 0: more than 256 bytes) is
   extended with realloc, which lets the allocator extend it in place or remap its pages (mremap) instead of allocating, copying and
   freeing (the copy touched fresh pages: ~75% of the page faults of hamnth). The object keeps its identity as far as the caller is
   concerned: the result replaces v. A pooled block (small) moves as before. The pointer map (desc), the length, the element size and the
   elements are unchanged; only cap changes. FMN_DROP_ALL: the old address leaves the registry and the new one enters. */
static fmn_ref fmn_vector_regrow(fmn_ref v, int64_t cap) {
  fmn_vector *p = FMN_VECTOR(v), *q;
  size_t bytes;
  if (cap < p->len) return fmn_vector_move(v, cap);
#ifdef FMN_HUGE
  if (p->h.cls != 0 && p->h.cls != FMN_HUGE_CLS) return fmn_vector_move(v, cap);
#else
  if (p->h.cls != 0) return fmn_vector_move(v, cap);
#endif
  if (p->esize == 0 || (uint64_t)cap > (uint64_t)(SIZE_MAX / 2 - sizeof(fmn_vector)) / p->esize) fmn_oom();
  bytes = FMN_VECTOR_BYTES(cap, p->esize);      /* H22-8: data padded to 8 bytes */
#ifdef FMN_HUGE
  if (p->h.cls == 0 && bytes >= FMN_HUGE_MIN) return fmn_vector_move(v, cap);   /* PERF-thp: malloc block to a huge one, one copy */
#endif
#ifdef FMN_DROP_ALL
  fmn_reg_del(p);
#endif
#ifdef FMN_HUGE
  if (p->h.cls == FMN_HUGE_CLS) q = (fmn_vector *)fmn_huge_resize(&p->h, bytes);
  else
#endif
  q = (fmn_vector *)realloc(p, bytes);
  if (q == NULL) fmn_oom();
#ifdef FMN_DROP_ALL
  fmn_reg_add(q);
#endif
#ifndef FMN_MT
#else
  FMN_MT_OWN_REALLOC(&p->h, &q->h);   /* T1c-2 (FMN_CHECK): the domain goes with the block (fmn_mt_owner.h) */
#endif
  q->cap = cap;
  return &q->h;
}
#endif

/* set i x v: out of range the vector comes back unchanged (and the element is released) */
static fmn_ref fmn_vector_set(int64_t i, const void *x, fmn_ref v, const char *where) {
  fmn_ref r;
  (void)where;
  if (!FMN_VECTOR_IN_RANGE(v, i)) { fmn_vector_drop_elem(FMN_VECTOR(v)->desc, (const unsigned char *)x); return v; }
#ifdef FMN_RC
#ifndef FMN_MT
  if (v->rc == 1) {
#else
  if (FMN_RC_READ(v) == 1) {
#endif
    fmn_vector_drop_elem(FMN_VECTOR(v)->desc, fmn_vector_elem(v, i));
    memcpy(fmn_vector_elem(v, i), x, FMN_VECTOR(v)->esize);
    FMN_STAT(fmn_n_inplace++);
    return v;
  }
  fmn_vector_shared("set", v, where);
#endif
  FMN_STAT(fmn_n_copied++);
  r = fmn_vector_new(FMN_VECTOR(v)->len, FMN_VECTOR(v)->esize, FMN_VECTOR(v)->desc);
  memcpy(FMN_VECTOR(r)->data, FMN_VECTOR(v)->data, (size_t)FMN_VECTOR(v)->len * FMN_VECTOR(v)->esize);
  FMN_VECTOR(r)->len = FMN_VECTOR(v)->len;
  memcpy(fmn_vector_elem(r, i), x, FMN_VECTOR(v)->esize);
  fmn_vector_dup_range(r, 0, i);
  fmn_vector_dup_range(r, i + 1, FMN_VECTOR(r)->len);
  FMN_RC_DROP(v);
  return r;
}

/* swap i j v: when either index is out of range the vector comes back unchanged */
static fmn_ref fmn_vector_swap(int64_t i, int64_t j, fmn_ref v, const char *where) {
  size_t es = FMN_VECTOR(v)->esize, k;
  unsigned char *a, *b;
  (void)where;
  if (!FMN_VECTOR_IN_RANGE(v, i) || !FMN_VECTOR_IN_RANGE(v, j) || i == j) return v;
#ifdef FMN_RC
#ifndef FMN_MT
  if (v->rc != 1) {
#else
  if (FMN_RC_READ(v) != 1) {
#endif
    fmn_ref r;
    fmn_vector_shared("swap", v, where);
    FMN_STAT(fmn_n_copied++);
    r = fmn_vector_copy(v, 0);
    fmn_drop(v);
    v = r;
  } else FMN_STAT(fmn_n_inplace++);
#else
  FMN_STAT(fmn_n_copied++);
  v = fmn_vector_copy(v, 0);
#endif
  a = fmn_vector_elem(v, i); b = fmn_vector_elem(v, j);
  for (k = 0; k < es; k++) { unsigned char t = a[k]; a[k] = b[k]; b[k] = t; }
  return v;
}

/* push x v */
static fmn_ref fmn_vector_push(const void *x, fmn_ref v, const char *where) {
  int64_t n = FMN_VECTOR(v)->len;
  fmn_ref r;
  (void)where;
#ifdef FMN_RC
#ifndef FMN_MT
  if (v->rc == 1) {
#else
  if (FMN_RC_READ(v) == 1) {
#endif
    if (n < FMN_VECTOR(v)->cap) { r = v; FMN_STAT(fmn_n_inplace++); }
    else { r = fmn_vector_regrow(v, fmn_vector_grown(n)); FMN_STAT(fmn_n_copied++); }      /* growth: not a copy of a shared vector */
  } else {
    fmn_vector_shared("push", v, where);
    FMN_STAT(fmn_n_copied++);
    r = fmn_vector_copy(v, fmn_vector_shared_cap(n));      /* RT-PERF1: not 2n; the copy is unique, its next pushes double */
    fmn_drop(v);
  }
#else
  FMN_STAT(fmn_n_copied++);
  r = fmn_vector_copy(v, n + 1);
#endif
  memcpy(fmn_vector_elem(r, n), x, FMN_VECTOR(r)->esize);
  FMN_VECTOR(r)->len = n + 1;
  return r;
}

/* the index rule of Array.slice: a negative index counts from the end, both ends are clamped */
static int64_t fmn_vector_index(int64_t i, int64_t len) {
  if (i < 0) { i += len; return i < 0 ? 0 : i; }
  return i > len ? len : i;
}

/* slice from to v: v is CONSUMED (V4 step 4). A unique vector is cut in place: the elements outside the range lose their counts, the
   live part moves down to index 0 and the capacity stays, so a trim followed by pushes does not copy again; when the length falls far
   below the capacity (len * 4 < cap, cap > 64) the live part moves into a smaller block, one copy. A shared vector gives a new
   vector (as before) and loses one count. Without counts (the oracle) v is only borrowed: a new vector. */
static fmn_ref fmn_vector_slice_gen(int64_t from, int64_t to, fmn_ref v) {
  int64_t n = FMN_VECTOR(v)->len, a = fmn_vector_index(from, n), b = fmn_vector_index(to, n);
  fmn_ref r;
  if (b < a) b = a;
#ifdef FMN_RC
#ifndef FMN_MT
  if (v->rc == 1) {
#else
  if (FMN_RC_READ(v) == 1) {
#endif
    fmn_vector *p = FMN_VECTOR(v);
    int64_t len = b - a, i;
    if (p->desc != NULL) {
      for (i = 0; i < a; i++) fmn_vector_drop_elem(p->desc, fmn_vector_elem(v, i));
      for (i = b; i < n; i++) fmn_vector_drop_elem(p->desc, fmn_vector_elem(v, i));
    }
    if (a > 0 && len > 0) memmove(p->data, fmn_vector_elem(v, a), (size_t)len * p->esize);
    p->len = len;
    FMN_STAT(fmn_n_inplace++);
    if (p->cap > 64 && len * 4 < p->cap) { r = fmn_vector_move(v, fmn_vector_grown(len)); FMN_STAT(fmn_n_copied++); return r; }
    return v;
  }
#endif
  r = fmn_vector_new(b - a, FMN_VECTOR(v)->esize, FMN_VECTOR(v)->desc);
  if (b > a) memcpy(FMN_VECTOR(r)->data, fmn_vector_elem(v, a), (size_t)(b - a) * FMN_VECTOR(v)->esize);
  FMN_VECTOR(r)->len = b - a;
  fmn_vector_dup_range(r, 0, b - a);
  FMN_RC_DROP(v);
  return r;
}

/* RT-PERF2 2: the call sites of generated code get the common case inline: from 0 up to a length within the vector, one owner, elements without
   references (no descriptor), and no move to a smaller block (the rule of the general function: len * 4 < cap with cap > 64). Only the length
   changes, as in the general function, which does everything else (clamping, negative indexes, references, shared vectors, the oracle). */
static inline FMN_ALWAYS_INLINE fmn_ref fmn_vector_slice(int64_t from, int64_t to, fmn_ref v) {
#ifdef FMN_RC
  fmn_vector *p = FMN_VECTOR(v);
#ifndef FMN_MT
  if (from == 0 && to >= 0 && to <= p->len && v->rc == 1 && p->desc == NULL && (p->cap <= 64 || to * 4 >= p->cap)) {
#else
  if (from == 0 && to >= 0 && to <= p->len && FMN_RC_READ(v) == 1 && p->desc == NULL && (p->cap <= 64 || to * 4 >= p->cap)) {
#endif
    p->len = to;
    FMN_STAT(fmn_n_inplace++);
    return v;
  }
#endif
  return fmn_vector_slice_gen(from, to, v);
}

/* append a b: a is consumed (extended in place when it is unique and has room; a unique one without room moves), b is borrowed */
static fmn_ref fmn_vector_append(fmn_ref a, fmn_ref b, const char *where) {
  int64_t la = FMN_VECTOR(a)->len, lb = FMN_VECTOR(b)->len, n = la + lb;
  fmn_ref r;
  (void)where;
  if (lb == 0) return a;
#ifdef FMN_RC
#ifndef FMN_MT
  if (a == b && a->rc == 1) { FMN_RC_DUP(a); r = fmn_vector_append(a, b, where); FMN_RC_DROP(b); return r; }      /* the same unique vector twice (the Rc pass never does this): do not free b under the copy */
#else
  if (a == b && FMN_RC_READ(a) == 1) { FMN_RC_DUP(a); r = fmn_vector_append(a, b, where); FMN_RC_DROP(b); return r; }      /* the same unique vector twice (the Rc pass never does this): do not free b under the copy */
#endif
#ifndef FMN_MT
  if (a->rc == 1) {
#else
  if (FMN_RC_READ(a) == 1) {
#endif
    if (FMN_VECTOR(a)->cap >= n) { r = a; FMN_STAT(fmn_n_inplace++); }
    else { int64_t g = fmn_vector_grown(la); r = fmn_vector_regrow(a, g < n ? n : g); FMN_STAT(fmn_n_copied++); }
  } else {
    if (la > 0) fmn_vector_shared("append", a, where);
    FMN_STAT(fmn_n_copied++);
    r = fmn_vector_copy(a, n);
    fmn_drop(a);
  }
#else
  FMN_STAT(fmn_n_copied++);
  r = fmn_vector_copy(a, n);
#endif
  memcpy(fmn_vector_elem(r, la), FMN_VECTOR(b)->data, (size_t)lb * FMN_VECTOR(b)->esize);
  FMN_VECTOR(r)->len = n;
  fmn_vector_dup_range(r, la, n);
  return r;
}

/* take i v out (v borrowed, the index in range): the element is MOVED out of a unique vector, whose reference words then hold a
   placeholder (the static empty list, counted) that the following set at the same index overwrites and drops; a shared vector gives a
   counted copy. The generated code does this inline for the element's type (CGen `vectorCall`, "unsafeTake"); this is the same for
   any element, used by the runtime test. */
static void fmn_vector_take(int64_t i, fmn_ref v, void *out) {
  const fmn_vdesc *d = FMN_VECTOR(v)->desc;
  unsigned char *e;
  if (!FMN_VECTOR_IN_RANGE(v, i)) { fprintf(stderr, "fmn_vector_take: index %lld out of range\n", (long long)i); abort(); }
  e = fmn_vector_elem(v, i);
  memcpy(out, e, FMN_VECTOR(v)->esize);
#ifdef FMN_RC
  if (d != NULL) {
    uint32_t k;
    for (k = 0; k < d->nref; k++) {
#ifndef FMN_MT
      if (v->rc == 1) *(fmn_ref *)(void *)(e + d->off[k]) = fmn_nil();
#else
      if (FMN_RC_READ(v) == 1) *(fmn_ref *)(void *)(e + d->off[k]) = fmn_nil();
#endif
      else fmn_dup(*(fmn_ref *)(void *)(e + d->off[k]));
    }
  }
#else
  (void)d;
#endif
}

#endif
