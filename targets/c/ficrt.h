/* ficrt.h -- minimal Ficcus runtime sketch (C99, standard library only).
 *
 * Value model (user's design, 5 Nov):
 *   - records and tuples are plain C structs with value semantics: passed, returned and
 *     stored by value, on the stack or inline in other structs, vectors and heap objects;
 *     a struct that contains references owns one count on each of them;
 *   - custom types (unions) are the heap objects: an 8 byte header {rc, tag, nptr}, then
 *     `nptr` reference fields, then scalar fields; nullary constructors and small
 *     immediates are tagged scalars (low bit 1) that dup/drop skip;
 *   - vectors are heap objects holding elements inline: tag FIC_TAG_VEC_REF when the
 *     elements are references, FIC_TAG_VEC_RAW when they are plain values without
 *     references (the case for a vector of records of numbers);
 *   - reference counts are not atomic (single thread); FIC_IMMORTAL marks static objects.
 * Counters exist only so the tests can check for leaks and report allocation traffic.
 */
#ifndef FICRT_H
#define FICRT_H

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* cls: allocation size class in 8 byte units (0 = plain malloc), so a free needs no size */
typedef struct fic_hdr { uint32_t rc; uint16_t tag; uint8_t nptr; uint8_t cls; } fic_hdr;
typedef fic_hdr *fic_ref;

#define FIC_SCALAR(n)       ((fic_ref)(((uintptr_t)(n) << 1) | 1u))
#define FIC_IS_SCALAR(p)    ((((uintptr_t)(p)) & 1u) != 0)
#define FIC_SCALAR_VALUE(p) ((uintptr_t)(p) >> 1)
#define FIC_IMMORTAL        0x40000000u
#define FIC_TAG_VEC_REF     0xFFFFu
#define FIC_TAG_VEC_RAW     0xFFFEu
#define FIC_TAG_CLOSURE     0xFFFDu   /* header, code pointer, nptr captured references, captured scalars */

/* Int is 64 bit two's complement and wraps: do the arithmetic unsigned. */
#define FIC_ADD64(a, b) ((int64_t)((uint64_t)(a) + (uint64_t)(b)))
#define FIC_MUL64(a, b) ((int64_t)((uint64_t)(a) * (uint64_t)(b)))

static size_t fic_live_objects, fic_total_allocs;

/* ---- allocator: size classes with free lists (compile with -DFIC_NO_POOL for plain malloc) ----
   Objects up to 256 bytes come from per-size free lists (classes of 8 byte steps, 16..256),
   carved from 1 MB slabs; a freed object goes on the list of its class (the class is in the
   header), so alloc and free are a few instructions and nothing is returned to the system
   until fic_pool_release(). Larger objects use malloc/free. Under AddressSanitizer the
   free objects are poisoned, so a use after free is still reported.
   Reuse tokens (drop-reuse) are unaffected: a token is a live object of the right class. */
#if defined(__SANITIZE_ADDRESS__)
#  define FIC_HAVE_ASAN 1
#elif defined(__has_feature)
#  if __has_feature(address_sanitizer)
#    define FIC_HAVE_ASAN 1
#  endif
#endif
#ifdef FIC_HAVE_ASAN
#  include <sanitizer/asan_interface.h>
#  define FIC_POISON(p, n)   ASAN_POISON_MEMORY_REGION((p), (n))
#  define FIC_UNPOISON(p, n) ASAN_UNPOISON_MEMORY_REGION((p), (n))
#else
#  define FIC_POISON(p, n)   ((void)0)
#  define FIC_UNPOISON(p, n) ((void)0)
#endif

#ifndef FIC_NO_POOL
#define FIC_MAX_CLASS  32
#define FIC_SLAB_BYTES ((size_t)1 << 20)
static void *fic_free_list[FIC_MAX_CLASS + 1];
static unsigned char *fic_bump, *fic_bump_end;
static void *fic_slabs;                         /* chain of slabs: the first word links to the next */
static size_t fic_slab_count;

static void *fic_bump_alloc(size_t n) {
  unsigned char *p;
  if ((size_t)(fic_bump_end - fic_bump) < n) {
    unsigned char *slab = (unsigned char *)malloc(FIC_SLAB_BYTES);
    if (slab == NULL) abort();
    *(void **)slab = fic_slabs; fic_slabs = slab; fic_slab_count++;
    fic_bump = slab + 16; fic_bump_end = slab + FIC_SLAB_BYTES;
    FIC_POISON(fic_bump, (size_t)(fic_bump_end - fic_bump));
  }
  p = fic_bump; fic_bump += n;
  return p;
}
static void fic_pool_release(void) {            /* give every slab back (all objects must be dead) */
  while (fic_slabs != NULL) { void *next = *(void **)fic_slabs; free(fic_slabs); fic_slabs = next; }
  memset(fic_free_list, 0, sizeof fic_free_list);
  fic_bump = fic_bump_end = NULL; fic_slab_count = 0;
}
#endif

static void *fic_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {
  fic_hdr *h;
  if (nptr > 255) abort();
#ifndef FIC_NO_POOL
  {
    size_t c = (bytes + 7) >> 3;
    if (c < 2) c = 2;
    if (c <= FIC_MAX_CLASS) {
      h = (fic_hdr *)fic_free_list[c];
      if (h != NULL) { fic_free_list[c] = *(void **)h; FIC_UNPOISON((char *)h + 8, c * 8 - 8); }
      else { h = (fic_hdr *)fic_bump_alloc(c * 8); FIC_UNPOISON(h, c * 8); }
      h->cls = (uint8_t)c;
    } else { h = (fic_hdr *)malloc(bytes); if (h == NULL) abort(); h->cls = 0; }
  }
#else
  h = (fic_hdr *)malloc(bytes);
  if (h == NULL) abort();
  h->cls = 0;
#endif
  h->rc = 1; h->tag = tag; h->nptr = (uint8_t)nptr;
  fic_live_objects++; fic_total_allocs++;
  return h;
}

/* free an object whose count is zero or that was moved out (a reuse token not reused) */
static void fic_free_obj(void *o) {
  fic_live_objects--;
#ifndef FIC_NO_POOL
  {
    unsigned c = ((fic_hdr *)o)->cls;
    if (c != 0) {
      *(void **)o = fic_free_list[c]; fic_free_list[c] = o;
      FIC_POISON((char *)o + 8, (size_t)c * 8 - 8);
      return;
    }
  }
#endif
  free(o);
}

typedef struct fic_vec { fic_hdr h; int64_t len; int64_t cap; size_t esize; unsigned char data[]; } fic_vec;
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
      fic_ref *items = (fic_ref *)v->data;
      for (int64_t i = 0; i < v->len; i++) next = fic_release_child(items[i], next);
    } else if (o->tag != FIC_TAG_VEC_RAW) {
      fic_ref *kid = (fic_ref *)(o + 1);
      if (o->tag == FIC_TAG_CLOSURE) kid = (fic_ref *)((char *)kid + sizeof(void *));  /* skip the code pointer */
      for (uint16_t i = 0; i < o->nptr; i++) next = fic_release_child(kid[i], next);
    }
    fic_free_obj(o);
    o = next;
  }
}

/* ---- vectors (the Array standard library as a Vector) --------------------------------
   Parameters are owned (consumed) unless marked borrowed. An element is passed as a
   pointer to its bytes; for REF vectors the element is a fic_ref and ownership of that
   reference passes to the vector. */

static unsigned char *fic_vec_at(fic_ref v, int64_t i) { return FIC_VEC(v)->data + (size_t)i * FIC_VEC(v)->esize; }

/* one element store: esize is read from the vector object, so a plain memcpy(dst, x, esize) is a library call per element; the three
   common sizes are stored with a constant size (inlined: a byte store, a 32 bit store, a 64 bit store), anything else by memcpy
   (STAGE4-FIX1 step 6: the hand C baseline must not pay for a run time size that the generated Ficcus C does not have) */
static inline void fic_vec_put(void *d, const void *x, size_t es) {
  if (es == 8) memcpy(d, x, 8);
  else if (es == 4) memcpy(d, x, 4);
  else if (es == 1) memcpy(d, x, 1);
  else memcpy(d, x, es);
}

static fic_ref fic_vec_new(int64_t cap, size_t esize, uint16_t tag) {
  fic_vec *v = (fic_vec *)fic_alloc(sizeof(fic_vec) + (size_t)cap * esize, tag, 0);
  v->len = 0; v->cap = cap; v->esize = esize;
  return &v->h;
}

static void fic_vec_dup_elems(fic_ref v, int64_t from, int64_t n) { /* count the copies of references */
  if (v->tag == FIC_TAG_VEC_REF)
    for (int64_t i = 0; i < n; i++) fic_dup(((fic_ref *)FIC_VEC(v)->data)[from + i]);
}

static fic_ref fic_vec_repeat(int64_t n, const void *x, size_t esize, uint16_t tag) {
  fic_ref v;
  if (n <= 0) { if (tag == FIC_TAG_VEC_REF) fic_drop(*(const fic_ref *)x); return fic_vec_new(0, esize, tag); }
  v = fic_vec_new(n, esize, tag);
  if (esize == 1) memset(FIC_VEC(v)->data, *(const unsigned char *)x, (size_t)n);
  else for (int64_t i = 0; i < n; i++) fic_vec_put(fic_vec_at(v, i), x, esize);
  if (tag == FIC_TAG_VEC_REF) { fic_ref p = *(const fic_ref *)x; if (!FIC_IS_SCALAR(p)) p->rc += (uint32_t)(n - 1); }
  FIC_VEC(v)->len = n;
  return v;
}

static void *fic_vec_get(fic_ref v, int64_t i) {                /* borrowed in, borrowed out; NULL = Nothing */
  return (i >= 0 && i < FIC_VEC(v)->len) ? fic_vec_at(v, i) : NULL;
}

static fic_ref fic_vec_copy(fic_ref v) {                        /* v borrowed */
  fic_vec *p = FIC_VEC(v);
  fic_ref c = fic_vec_new(p->len, p->esize, v->tag);
  memcpy(FIC_VEC(c)->data, p->data, (size_t)p->len * p->esize);
  FIC_VEC(c)->len = p->len;
  fic_vec_dup_elems(c, 0, p->len);
  return c;
}

static fic_ref fic_vec_push(fic_ref v, const void *x) {         /* append one element; in place when unique with room */
  fic_vec *p = FIC_VEC(v);
  int64_t n = p->len + 1;
  if (v->rc != 1 || p->cap < n) {                               /* grow (amortized doubling) or copy */
    int64_t cap = p->len < 4 ? 4 : 2 * p->len;
    fic_ref r = fic_vec_new(cap, p->esize, v->tag);
    memcpy(FIC_VEC(r)->data, p->data, (size_t)p->len * p->esize);
    FIC_VEC(r)->len = p->len;
    if (v->rc == 1) fic_free_obj(v);                            /* moved: free the shell only */
    else { fic_vec_dup_elems(r, 0, p->len); v->rc--; }
    v = r; p = FIC_VEC(v);
  }
  fic_vec_put(fic_vec_at(v, p->len), x, p->esize);
  p->len = n;
  return v;
}

static fic_ref fic_vec_unique(fic_ref v) {                      /* make v safe to update in place */
  if (v->rc == 1) return v;
  { fic_ref c = fic_vec_copy(v); v->rc--; return c; }
}

static fic_ref fic_vec_set(fic_ref v, int64_t i, const void *x) { /* in place when v is unique */
  if (i < 0 || i >= FIC_VEC(v)->len) { if (v->tag == FIC_TAG_VEC_REF) fic_drop(*(const fic_ref *)x); return v; }
  if (v->rc != 1) { fic_ref c = fic_vec_copy(v); v->rc--; v = c; }
  if (v->tag == FIC_TAG_VEC_REF) fic_drop(*(fic_ref *)fic_vec_at(v, i));
  fic_vec_put(fic_vec_at(v, i), x, FIC_VEC(v)->esize);
  return v;
}

static int64_t fic_vec_index(int64_t i, int64_t len) {          /* Array.slice index rule */
  int64_t p = i < 0 ? len + i : i;
  return p < 0 ? 0 : (p > len ? len : p);
}

static fic_ref fic_vec_slice(fic_ref v, int64_t from, int64_t to) { /* v borrowed */
  fic_vec *p = FIC_VEC(v);
  int64_t a = fic_vec_index(from, p->len), b = fic_vec_index(to, p->len);
  fic_ref r;
  if (a > b) a = b;
  r = fic_vec_new(b - a, p->esize, v->tag);
  memcpy(FIC_VEC(r)->data, fic_vec_at(v, a), (size_t)(b - a) * p->esize);
  FIC_VEC(r)->len = b - a;
  fic_vec_dup_elems(r, 0, b - a);
  return r;
}

static fic_ref fic_vec_append(fic_ref a, fic_ref b) {           /* consumes both */
  fic_vec *pa = FIC_VEC(a), *pb = FIC_VEC(b);
  int64_t la = pa->len, n = pa->len + pb->len;
  fic_ref r;
  if (a->rc == 1 && pa->cap >= n) {
    r = a;                                                      /* room to grow in place */
  } else {
    r = fic_vec_new(n, pa->esize, a->tag);
    memcpy(FIC_VEC(r)->data, pa->data, (size_t)la * pa->esize);
    if (a->rc == 1) fic_free_obj(a);                            /* moved: free the shell only */
    else { fic_vec_dup_elems(r, 0, la); a->rc--; }
    FIC_VEC(r)->len = la;
  }
  memcpy(fic_vec_at(r, la), pb->data, (size_t)pb->len * pb->esize);
  fic_vec_dup_elems(r, la, pb->len);
  FIC_VEC(r)->len = n;
  fic_drop(b);
  return r;
}

#endif
