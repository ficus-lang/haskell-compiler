/* fic_mt.h -- T1c-m (docs/T1C-REFRESH.md sections 3 and 8): the multi-thread (MT) variant of the counts, the drop and the pool,
 * under the macro FIC_MT. Measurement slice: no program starts a second thread yet.
 *
 * This file is not included as a whole. It is a list of SECTIONS; each replaces one block of runtime/fic_rt.h or
 * runtime/fic_vector.h in an MT build. A program compiled with FICUS_MT=1 gets those files with every block wrapped as
 *
 *     #ifndef FIC_MT
 *     <the block, unchanged>
 *     #else
 *     <the section>
 *     #endif
 *
 * (Ficus.Mono.MtPatch; runtime/mt_patch.py applies the same rule for the runtime tests). Without FICUS_MT=1 nothing changes, so the
 * C of every program is the C of before; with it and without -DFIC_MT the preprocessed C is the same as before too.
 *
 * A section starts with four lines: `/` `*@mt FILE COUNT`, the first line of the block, its last line, `*` `/`. The block is the COUNT
 * lines from its first line, which must occur exactly once in FILE; its last line must be the one given. The section ends at the
 * line `/` `*@end*` `/`. Text outside the sections (this comment) is not emitted.
 *
 * The MT rules (T1-D9 to T1-D11, refreshed):
 *   - the count of a LOCAL object (reachable from one domain, so from one thread) stays a plain integer, as in ST mode;
 *   - a SHARED object has bit 31 set (FIC_SHARED | count) and is counted with atomics; statics are sticky (FIC_IMMORTAL is
 *     FIC_SHARED | FIC_STICKY), and nothing changes their count. dup: `if ((int32_t)rc >= 0) rc++`; drop: `if ((int32_t)rc > 1)
 *     rc--; else if (rc == 1) free; else flagged path`. The release of a child in the drop (FIC_RELEASE_CHILD and PERF-free's
 *     chain fast path) has the same test per child;
 *   - the pool is per thread (FIC_TLS): free lists, bump region, slab chain, drop stack, live count. A slab is aligned to its size,
 *     so the slab of a cell is its address rounded down, and the slab's header names its owner heap. A cell freed by another thread
 *     goes on the owner's remote list (a lock-free stack); the owner takes the whole list when one of its class lists is empty;
 *     (-DFIC_MT_ADOPT, a measurement switch: no owner test, every cell goes on the freeing thread's lists; memory then drifts from
 *     producers to consumers, see test_mt's remote row);
 *   - the exclusive rule (T1-D10): at HOIST's entry (fic_vector_own) and in FIC_VECTOR_UNIQUE_AT / _ROOM, a flagged object whose
 *     acquire-loaded count is FIC_SHARED | 1 has one holder and no way to get another: it is made local (rc = 1) and written in place.
 *
 * Reads of a count in the fast paths are plain loads (as Koka and Lean 4 do: a local object is touched by one thread only, and the
 * flag of a shared one never goes away while others hold it); under ThreadSanitizer they are relaxed atomic loads, so TSan sees no
 * race. */

/*@mt fic_rt.h 1
#define FIC_IMMORTAL        0x40000000u
#define FIC_IMMORTAL        0x40000000u
*/
#define FIC_SHARED          0x80000000u   /* T1c-m: an object reachable from more than one domain: counted with atomics */
#define FIC_STICKY          0x40000000u   /* with FIC_SHARED: a static or a global; its count never changes */
#define FIC_IMMORTAL        0xC0000000u   /* MT: statics are shared and sticky (T1-D9) */
#if defined(__TINYC__)
#  define FIC_TLS                         /* tcc has no TLS: an MT program runs on one thread there (T1-D11) */
#else
#  define FIC_TLS __thread
#endif
#if defined(__SANITIZE_THREAD__)
#  define FIC_MT_TSAN 1
#elif defined(__has_feature)
#  if __has_feature(thread_sanitizer)
#    define FIC_MT_TSAN 1
#  endif
#endif
/* the exclusive rule's reclaim is out of line: inlined into fic_vector_own (HOIST's entry) it cost fannkuch_vec 14% more instructions.
   The other flagged paths stay inline: out of line, the per child release cost bintree 12% more */
#if defined(__GNUC__)
#  define FIC_COLD __attribute__((noinline, cold))
#else
#  define FIC_COLD
#endif
#ifdef FIC_MT_TSAN
#  define FIC_RC_READ(p) __atomic_load_n(&(p)->rc, __ATOMIC_RELAXED)
#else
#  define FIC_RC_READ(p) ((p)->rc)
#endif
/*@end*/

/*@mt fic_rt.h 1
static size_t fic_live_objects, fic_total_allocs;
static size_t fic_live_objects, fic_total_allocs;
*/
static FIC_TLS size_t fic_live_objects, fic_total_allocs;    /* MT: per thread (T1c-1 sums them at the end) */
/*@end*/

/*@mt fic_rt.h 23
#define FIC_SLAB_BYTES ((size_t)1 << 20)
}
*/
#define FIC_SLAB_BYTES ((size_t)1 << 20)
/* MT: the heap of a thread is its remote list. A slab starts with { next slab of the chain, owner heap, the block malloc gave } and
   is FIC_SLAB_BYTES aligned (a block of twice the size; only the slab's pages are touched). */
typedef struct fic_heap { void *remote; } fic_heap;
typedef struct fic_slab { void *next; fic_heap *owner; void *block; void *spare; } fic_slab;
static FIC_TLS void *fic_free_list[FIC_MAX_CLASS + 1];
static FIC_TLS unsigned char *fic_bump, *fic_bump_end;
static FIC_TLS void *fic_slabs;                     /* chain of slabs: the first word links to the next */
static FIC_TLS size_t fic_slab_count;
static FIC_TLS fic_heap fic_heap_self;
#define FIC_SLAB_OF(o) ((fic_slab *)((uintptr_t)(o) & ~(uintptr_t)(FIC_SLAB_BYTES - 1)))

static void *fic_bump_alloc(size_t n) {
  unsigned char *p;
  if ((size_t)(fic_bump_end - fic_bump) < n) {
    unsigned char *block = (unsigned char *)malloc(2 * FIC_SLAB_BYTES), *slab;
    fic_slab *s;
    if (block == NULL) abort();
    slab = (unsigned char *)(((uintptr_t)block + FIC_SLAB_BYTES - 1) & ~(uintptr_t)(FIC_SLAB_BYTES - 1));
    s = (fic_slab *)slab;
    s->next = fic_slabs; s->owner = &fic_heap_self; s->block = block; s->spare = NULL;
    fic_slabs = slab; fic_slab_count++;
    fic_bump = slab + sizeof(fic_slab); fic_bump_end = slab + FIC_SLAB_BYTES;
    FIC_POISON(fic_bump, (size_t)(fic_bump_end - fic_bump));
  }
  p = fic_bump; fic_bump += n;
  return p;
}
static void fic_pool_release(void) {            /* give every slab of this thread back (all its objects must be dead) */
  while (fic_slabs != NULL) { fic_slab *s = (fic_slab *)fic_slabs; fic_slabs = s->next; free(s->block); }
  memset(fic_free_list, 0, sizeof fic_free_list);
  fic_bump = fic_bump_end = NULL; fic_slab_count = 0; fic_heap_self.remote = NULL;
}
/* the cells other threads freed (the link is the cell's second word; its header, with the class, is kept): onto the class lists */
static void *fic_pool_take_remote(size_t c) {
  void *r = __atomic_exchange_n(&fic_heap_self.remote, (void *)NULL, __ATOMIC_ACQUIRE);
  while (r != NULL) {
    void *nx = ((void **)r)[1];
    unsigned k = ((fic_hdr *)r)->cls;
    *(void **)r = fic_free_list[k]; fic_free_list[k] = r;
    FIC_POISON((char *)r + 8, (size_t)k * 8 - 8);
    r = nx;
  }
  return fic_free_list[c];
}
/* a cell of another thread's slab: onto its owner's remote list */
static void fic_free_remote(void *o) {
  fic_heap *h = FIC_SLAB_OF(o)->owner;
  void *top = __atomic_load_n(&h->remote, __ATOMIC_RELAXED);
  do ((void **)o)[1] = top;
  while (!__atomic_compare_exchange_n(&h->remote, &top, o, 1, __ATOMIC_RELEASE, __ATOMIC_RELAXED));
}
/*@end*/

/*@mt fic_rt.h 37
static inline void *fic_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {
}
*/
static inline void *fic_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {
  fic_hdr *h;
  if (nptr > 255) abort();
#ifndef FIC_NO_POOL
  {
    size_t c = (bytes + 7) >> 3;
    if (c < 2) c = 2;
    if (c <= FIC_MAX_CLASS) {
      h = (fic_hdr *)fic_free_list[c];
      if (h == NULL && __atomic_load_n(&fic_heap_self.remote, __ATOMIC_RELAXED) != NULL) h = (fic_hdr *)fic_pool_take_remote(c);
      if (h != NULL) { fic_free_list[c] = *(void **)h; FIC_UNPOISON((char *)h + 8, c * 8 - 8); }
      else { h = (fic_hdr *)fic_bump_alloc(c * 8); FIC_UNPOISON(h, c * 8); }
      h->cls = (uint8_t)c;
    }
#ifdef FIC_HUGE
    else if (bytes >= FIC_HUGE_MIN) { h = fic_huge_alloc(bytes); if (h == NULL) abort(); }
#endif
    else { h = (fic_hdr *)malloc(bytes); if (h == NULL) abort(); h->cls = 0; }
  }
#else
  {
    size_t c = (bytes + 7) >> 3;
    if (c < 2) c = 2;
    h = (fic_hdr *)malloc(c * 8);
    if (h == NULL) abort();
    h->cls = c <= FIC_MAX_CLASS ? (uint8_t)c : 0;
  }
#endif
  h->rc = 1; h->tag = tag; h->nptr = (uint8_t)nptr;
  fic_live_objects++; fic_total_allocs++;
#ifdef FIC_STATS
  if (fic_live_objects > fic_peak_live) fic_peak_live = fic_live_objects;
#endif
#ifdef FIC_DROP_ALL
  fic_reg_add(h);
#endif
  return h;
}
/*@end*/

/*@mt fic_rt.h 20
static inline void fic_free_obj(void *o) {
}
*/
static inline void fic_free_obj(void *o) {
  fic_live_objects--;
#ifdef FIC_DROP_ALL
  fic_reg_del(o);
#endif
#ifndef FIC_NO_POOL
  {
    unsigned c = ((fic_hdr *)o)->cls;
#ifdef FIC_HUGE
    if (c == FIC_HUGE_CLS) { fic_huge_free(o); return; }
#endif
    if (c != 0) {
#ifndef FIC_MT_ADOPT
      if (FIC_SLAB_OF(o)->owner != &fic_heap_self) { fic_free_remote(o); return; }    /* MT: a cell of another thread */
#endif
      *(void **)o = fic_free_list[c]; fic_free_list[c] = o;
      FIC_POISON((char *)o + 8, (size_t)c * 8 - 8);
      return;
    }
  }
#endif
  free(o);
}
/*@end*/

/*@mt fic_rt.h 15
static inline fic_ref fic_dup(fic_ref p) {
static inline void fic_drop_shared(fic_ref p) { FIC_STAT(fic_n_drop++); p->rc--; }
*/
/* MT: the flagged paths are out of line (cold). A shared count never reaches FIC_STICKY (2^30 holders). */
static void fic_drop_flagged(fic_ref p);
static void fic_dup_flagged(fic_ref p) {
  if ((p->rc & FIC_STICKY) == 0) __atomic_fetch_add(&p->rc, 1u, __ATOMIC_RELAXED);
}
/* a new reference to o: o is not consumed */
static inline fic_ref fic_dup(fic_ref p) {
  uint32_t r = FIC_RC_READ(p);
  FIC_STAT(fic_n_dup++);
#ifdef FIC_CHECK
  if ((int32_t)r >= 0 && r >= 0x7F000000u) { fprintf(stderr, "FIC_CHECK: reference count overflow\n"); abort(); }
#endif
  if ((int32_t)r >= 0) p->rc = r + 1;
  else fic_dup_flagged(p);
  return p;
}
/* give up one reference: frees the object (and what only it holds) when it was the last */
static inline void fic_drop(fic_ref p) {
  uint32_t r = FIC_RC_READ(p);
  FIC_STAT(fic_n_drop++);
  if ((int32_t)r > 1) p->rc = r - 1;
  else if (r == 1) fic_free_slow(p);
  else fic_drop_flagged(p);
}
/* a shared object (count above 1) loses one count: it cannot die (drop specialization, S4) */
static inline void fic_drop_shared(fic_ref p) {
  uint32_t r = FIC_RC_READ(p);
  FIC_STAT(fic_n_drop++);
  if ((int32_t)r >= 0) p->rc = r - 1;
  else if ((r & FIC_STICKY) == 0) __atomic_fetch_sub(&p->rc, 1u, __ATOMIC_RELEASE);
}
/* the exclusive rule (T1-D10): a flagged object with one holder (this one) becomes local again; 1 when it did */
static FIC_COLD int fic_excl_reclaim(fic_ref p) {
  if ((int32_t)FIC_RC_READ(p) >= 0) return 0;
  if (__atomic_load_n(&p->rc, __ATOMIC_ACQUIRE) != (FIC_SHARED | 1u)) return 0;
  p->rc = 1;
  return 1;
}
/*@end*/

/*@mt fic_rt.h 1
static fic_ref *fic_dstack; static size_t fic_dtop, fic_dcap;
static fic_ref *fic_dstack; static size_t fic_dtop, fic_dcap;
*/
static FIC_TLS fic_ref *fic_dstack; static FIC_TLS size_t fic_dtop, fic_dcap;
/*@end*/

/*@mt fic_rt.h 70
#define FIC_RELEASE_CHILD(kexpr) do { \
}
*/
/* MT: a flagged child loses one count; 1 when that was the last (sticky objects never die) */
static int fic_release_flagged(fic_ref k) {
  if ((k->rc & FIC_STICKY) != 0) return 0;
  return __atomic_sub_fetch(&k->rc, 1u, __ATOMIC_ACQ_REL) == FIC_SHARED;
}
/* the release of one child: plain when local, atomic when flagged (the per child test of T1c-m) */
#define FIC_MT_RELEASES(k_, r_) ((int32_t)(r_) > 1 ? ((k_)->rc = (r_) - 1, 0) : (r_) == 1 ? 1 : fic_release_flagged(k_))

#define FIC_RELEASE_CHILD(kexpr) do { \
    fic_ref k_ = (kexpr); \
    uint32_t r_ = FIC_RC_READ(k_); \
    if (FIC_MT_RELEASES(k_, r_)) { \
      if (fic_is_leaf(k_)) fic_free_obj(k_); \
      else { if (next != NULL) fic_dpush(next); next = k_; } \
    } \
  } while (0)

static void fic_free_slow(fic_ref o) {            /* o has just lost its last count */
  size_t base = fic_dtop;
  FIC_STAT(fic_n_free_slow++);
  for (;;) {
    fic_ref next = NULL;                           /* continue with the last child that dies */
    /* PERF-free's chain fast path, with the flag test of the child */
    if (o->tag < 0xFFC0u && o->nptr == 1) {
      fic_ref k = *(fic_ref *)(void *)(o + 1);
      uint32_t r = FIC_RC_READ(k);
      if (FIC_MT_RELEASES(k, r)) {
        if (!fic_is_leaf(k)) { fic_free_obj(o); o = k; continue; }
        fic_free_obj(k);
      }
      fic_free_obj(o);
      goto pop;
    }
    if (o->tag < 0xFFC0u && o->nptr == 2) {
      FIC_RELEASE_CHILD(((fic_ref *)(void *)(o + 1))[0]);
      FIC_RELEASE_CHILD(((fic_ref *)(void *)(o + 1))[1]);
    } else
    switch (o->tag) {
    case FIC_TAG_VEC_REF: {
      fic_vec *v = FIC_VEC(o);
      int64_t i;
      for (i = 0; i < v->len; i++) FIC_RELEASE_CHILD(*(fic_ref *)(void *)(v->data + (size_t)i * v->esize));
      break; }
    case FIC_TAG_VEC_RAW: case FIC_TAG_STRING:
      break;
    case FIC_TAG_VECTOR: {
      fic_vector *v = FIC_VECTOR(o);
      const fic_vdesc *d = v->desc;
      if (d != NULL) {
        unsigned char *e = v->data;
        int64_t i;
        uint32_t k;
        for (i = 0; i < v->len; i++, e += v->esize)
          for (k = 0; k < d->nref; k++) FIC_RELEASE_CHILD(*(fic_ref *)(void *)(e + d->off[k]));
      }
      break; }
    case FIC_TAG_PAP: {
      fic_pap *p = (fic_pap *)o;
      uint32_t i;
      FIC_RELEASE_CHILD(p->fun);
      for (i = 0; i < p->nargs; i++) if ((p->mask >> i) & 1u) FIC_RELEASE_CHILD(p->args[i].p);
      break; }
    default: {
      char *kid = (char *)(o + 1);
      unsigned i, n = o->nptr;
      size_t stride = FIC_KID_STRIDE(o);
      if (o->tag == FIC_TAG_CLOSURE) kid += sizeof(void *);
      for (i = 0; i < n; i++) FIC_RELEASE_CHILD(*(fic_ref *)(void *)(kid + i * stride));
      break; }
    }
    fic_free_obj(o);
    if (next != NULL) { o = next; continue; }
  pop:
    if (fic_dtop > base) o = fic_dstack[--fic_dtop];
    else break;
  }
}

/* a flagged object loses one count (sticky: nothing); the last one frees it */
static void fic_drop_flagged(fic_ref p) {
  if (fic_release_flagged(p)) fic_free_slow(p);
}
/*@end*/

/*@mt fic_vector.h 1
#define FIC_VECTOR_UNIQUE_AT(v, i)   ((v)->rc == 1 && FIC_VECTOR_IN_RANGE(v, i))
#define FIC_VECTOR_UNIQUE_AT(v, i)   ((v)->rc == 1 && FIC_VECTOR_IN_RANGE(v, i))
*/
/* MT: the exclusive rule at the update (a flagged vector with one holder is made local; the test runs only when rc is not 1) */
#define FIC_VECTOR_EXCL(v)           ((v)->rc == 1 || fic_excl_reclaim(v))
#define FIC_VECTOR_UNIQUE_AT(v, i)   (FIC_VECTOR_EXCL(v) && FIC_VECTOR_IN_RANGE(v, i))
/*@end*/

/*@mt fic_vector.h 1
#define FIC_VECTOR_UNIQUE_ROOM(v)    ((v)->rc == 1 && FIC_VECTOR_ROOM(v))
#define FIC_VECTOR_UNIQUE_ROOM(v)    ((v)->rc == 1 && FIC_VECTOR_ROOM(v))
*/
#define FIC_VECTOR_UNIQUE_ROOM(v)    (FIC_VECTOR_EXCL(v) && FIC_VECTOR_ROOM(v))
/*@end*/

/*@mt fic_vector.h 9
static fic_ref fic_vector_own(fic_ref v, const char *where) {
}
*/
/* MT: the exclusive rule at HOIST's entry test: a vector that went through a shared phase and came back to one holder is written in
   place, with one atomic load per loop entry */
static fic_ref fic_vector_own(fic_ref v, const char *where) {
  fic_ref r;
  if (v->rc == 1 || fic_excl_reclaim(v)) return v;
  fic_vector_shared("update (at the entry of a loop)", v, where);
  FIC_STAT(fic_n_copied++);
  r = fic_vector_copy(v, FIC_VECTOR(v)->cap);
  FIC_RC_DROP(v);
  return r;
}
/*@end*/
