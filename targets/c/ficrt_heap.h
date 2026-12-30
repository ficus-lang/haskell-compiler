/* ficrt.h -- minimal Ficcus runtime sketch (C99, standard library only).
 *
 * Object layout (decision candidates, see the notes in each program):
 *   - every heap object starts with an 8 byte header {rc, tag, nptr};
 *   - after the header come `nptr` reference fields, then the scalar fields
 *     (unboxed Int, Float, ...), each in an 8 byte slot, so a generic drop only
 *     needs the header to find the children;
 *   - a reference is either a heap object or a tagged scalar (low bit 1) for
 *     nullary constructors and small immediates, which dup/drop skip;
 *   - vectors are a header plus length, capacity and the elements; the tag
 *     FIC_TAG_VEC_REF tells the generic drop that the elements are references;
 *   - reference counts are not atomic (single thread); an object with a huge
 *     count (FIC_IMMORTAL) is a static constant that is never freed.
 * Counters (fic_live_objects, fic_total_allocs) exist only so the tests can check
 * for leaks and report allocation traffic.
 */
#ifndef FICRT_HEAP_H
#define FICRT_HEAP_H

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct fic_hdr { uint32_t rc; uint16_t tag; uint16_t nptr; } fic_hdr;
typedef fic_hdr *fic_ref;

#define FIC_SCALAR(n)       ((fic_ref)(((uintptr_t)(n) << 1) | 1u))
#define FIC_IS_SCALAR(p)    ((((uintptr_t)(p)) & 1u) != 0)
#define FIC_SCALAR_VALUE(p) ((uintptr_t)(p) >> 1)
#define FIC_IMMORTAL        0x40000000u
#define FIC_TAG_VEC_REF         0xFFFFu

/* Int is 64 bit two's complement and wraps: do the arithmetic unsigned. */
#define FIC_ADD64(a, b) ((int64_t)((uint64_t)(a) + (uint64_t)(b)))
#define FIC_MUL64(a, b) ((int64_t)((uint64_t)(a) * (uint64_t)(b)))

static size_t fic_live_objects, fic_total_allocs;

static void *fic_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {
  fic_hdr *h = (fic_hdr *)malloc(bytes);
  if (h == NULL) abort();
  h->rc = 1; h->tag = tag; h->nptr = nptr;
  fic_live_objects++; fic_total_allocs++;
  return h;
}

typedef struct fic_vec { fic_hdr h; int64_t len; int64_t cap; fic_ref items[]; } fic_vec;
#define FIC_VEC(r) ((fic_vec *)(r))

static void fic_drop_slow(fic_ref o);

static fic_ref fic_dup(fic_ref p) { if (!FIC_IS_SCALAR(p)) p->rc++; return p; }

static void fic_drop(fic_ref p) { if (!FIC_IS_SCALAR(p) && --p->rc == 0) fic_drop_slow(p); }

/* A child whose count reaches zero is freed next; only the second and later dying
   children of one object recurse, so long chains do not overflow the C stack. */
static fic_ref fic_release_child(fic_ref k, fic_ref next) {
  if (FIC_IS_SCALAR(k) || --k->rc != 0) return next;
  if (next == NULL) return k;
  fic_drop_slow(k);
  return next;
}

static void fic_drop_slow(fic_ref o) { /* o->rc has just reached 0 */
  while (o != NULL) {
    fic_ref next = NULL;
    if (o->tag == FIC_TAG_VEC_REF) {
      fic_vec *v = FIC_VEC(o);
      for (int64_t i = 0; i < v->len; i++) next = fic_release_child(v->items[i], next);
    } else {
      fic_ref *kid = (fic_ref *)(o + 1);
      for (uint16_t i = 0; i < o->nptr; i++) next = fic_release_child(kid[i], next);
    }
    free(o); fic_live_objects--;
    o = next;
  }
}

/* ---- vectors of references (the Array standard library as a Vector) ----------
   Parameters are owned (consumed) unless marked borrowed. */

static fic_ref fic_vec_new(int64_t cap) {
  fic_vec *v = (fic_vec *)fic_alloc(sizeof(fic_vec) + (size_t)cap * sizeof(fic_ref), FIC_TAG_VEC_REF, 0);
  v->len = 0; v->cap = cap;
  return &v->h;
}

static fic_ref fic_vec_repeat(int64_t n, fic_ref x) {          /* consumes x */
  if (n <= 0) { fic_drop(x); return fic_vec_new(0); }
  fic_vec *v = FIC_VEC(fic_vec_new(n));
  for (int64_t i = 0; i < n; i++) v->items[i] = x;
  if (!FIC_IS_SCALAR(x)) x->rc += (uint32_t)(n - 1);            /* n references from one */
  v->len = n;
  return &v->h;
}

static fic_ref fic_vec_get(fic_ref v, int64_t i) {              /* borrowed in, borrowed out */
  fic_vec *p = FIC_VEC(v);
  return (i >= 0 && i < p->len) ? p->items[i] : NULL;
}

static fic_ref fic_vec_copy(fic_ref v) {                        /* borrowed in */
  fic_vec *p = FIC_VEC(v), *c = FIC_VEC(fic_vec_new(p->len));
  for (int64_t i = 0; i < p->len; i++) c->items[i] = fic_dup(p->items[i]);
  c->len = p->len;
  return &c->h;
}

static fic_ref fic_vec_set(fic_ref v, int64_t i, fic_ref x) {   /* in place when v is unique */
  if (i < 0 || i >= FIC_VEC(v)->len) { fic_drop(x); return v; }
  if (v->rc != 1) { fic_ref c = fic_vec_copy(v); v->rc--; v = c; }
  fic_drop(FIC_VEC(v)->items[i]);
  FIC_VEC(v)->items[i] = x;
  return v;
}

static int64_t fic_vec_index(int64_t i, int64_t len) {          /* Array.slice index rule */
  int64_t p = i < 0 ? len + i : i;
  return p < 0 ? 0 : (p > len ? len : p);
}

static fic_ref fic_vec_slice(fic_ref v, int64_t from, int64_t to) { /* v borrowed */
  fic_vec *p = FIC_VEC(v);
  int64_t a = fic_vec_index(from, p->len), b = fic_vec_index(to, p->len);
  if (a > b) a = b;
  fic_vec *r = FIC_VEC(fic_vec_new(b - a));
  for (int64_t i = a; i < b; i++) r->items[i - a] = fic_dup(p->items[i]);
  r->len = b - a;
  return &r->h;
}

static fic_ref fic_vec_append(fic_ref a, fic_ref b) {           /* consumes both */
  fic_vec *pa = FIC_VEC(a), *pb = FIC_VEC(b), *r;
  int64_t la = pa->len, n = pa->len + pb->len;
  if (a->rc == 1 && pa->cap >= n) {
    r = pa;                                                     /* room to grow in place */
  } else {
    r = FIC_VEC(fic_vec_new(n));
    if (a->rc == 1) {                                           /* move the elements, free the shell */
      memcpy(r->items, pa->items, (size_t)la * sizeof(fic_ref));
      free(a); fic_live_objects--;
    } else {
      for (int64_t i = 0; i < la; i++) r->items[i] = fic_dup(pa->items[i]);
      a->rc--;
    }
    r->len = la;
  }
  for (int64_t i = 0; i < pb->len; i++) r->items[la + i] = fic_dup(pb->items[i]);
  r->len = n;
  fic_drop(b);
  return &r->h;
}

#endif
