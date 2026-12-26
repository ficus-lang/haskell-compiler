/* fic_rt.h -- the runtime core of generated Ficus programs: header, allocator, reference counts, the generic drop,
 * vectors (STAGE4-PLAN slices S0 and S1). Derived from targets/c/ficrt.h (the sketch the 16 hand written target programs
 * use; that file is not changed). Standard library only, C99. Emitted first by CRuntime.prelude.
 *
 * Value model (decisions file, 5 Nov and rev 113):
 *   - records and tuples are C structs (value semantics); inside a heap object or a closure they are flattened;
 *   - custom types, vectors, strings and closures are heap objects with the 8 byte header {rc, tag, nptr, cls}; the
 *     `nptr` reference words follow the fixed part of the object (the header; for a closure also the code pointer),
 *     then the scalar words. So the drop of an object needs no type information;
 *   - nullary constructors are static immortal objects (one per tag, `fic_nul<tag>`), never scalars;
 *   - counts are not atomic (single thread). Static objects start at FIC_IMMORTAL and are counted like any other, so
 *     dup and drop have no branch for them and a static object is never "unique";
 *   - FIC_STATS prints counters at fic_shutdown, FIC_DROP_ALL registers every object and, at fic_shutdown, checks the
 *     layout of every one (every reference word is an object) and frees them all; FIC_CHECK aborts on count overflow
 *     and on a failed uniqueness check.
 */
#ifndef FIC_RT_H
#define FIC_RT_H

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* RT-PERF1 (part 4): a program built with -mpopcnt (`ficus make` passes it to gcc and clang on x86-64) may use the POPCNT instruction anywhere;
   a processor without it would stop with an illegal instruction. So the program asks the processor once, before main, and ends with one
   sentence when it is missing. Only where the compiler defines __POPCNT__ (the flag, or -march=native and the like); every other build,
   tcc, aarch64 and wasm32 included, has no such check. FIC_NO_POPCNT_CHECK leaves it out. */
#if defined(__POPCNT__) && (defined(__x86_64__) || defined(__i386__)) && defined(__GNUC__) && !defined(__TINYC__) && !defined(FIC_NO_POPCNT_CHECK)
#  include <cpuid.h>
static void fic_popcnt_check(void) __attribute__((constructor));
static void fic_popcnt_check(void) {
  unsigned a, b, c, d;
  int have = __get_cpuid(1u, &a, &b, &c, &d) && (c & (1u << 23)) != 0;
#  ifdef FIC_TEST_NO_POPCNT
  have = 0;                                       /* runtime/test_rtperf1_nopopcnt.c: the answer of a processor without it */
#  endif
  if (!have) {
    fputs("This program needs a processor with the POPCNT instruction, and this processor does not have it.\n", stderr);
    exit(1);
  }
}
#endif

/* RT-inline: the hot allocation and release paths are inlined at every site. GCC stops inlining a `static inline` function once the
   translation unit has grown (--param inline-unit-growth), and a large generated program then calls fic_alloc and fic_free_obj (LIFT-const:
   +6 %). always_inline for GCC and clang; empty for TinyC and other compilers (plain `static inline`), and empty in the sanitizer
   builds (FIC_NO_POOL: fic_alloc is malloc there; with -g every instrumented copy made GCC give up the variable tracking of a large
   function: "variable tracking size limit exceeded", a note that the example gates count as a failure). */
#if defined(__SANITIZE_ADDRESS__)
#  define FIC_RT_SAN 1
#elif defined(__has_feature)
#  if __has_feature(address_sanitizer)
#    define FIC_RT_SAN 1
#  endif
#endif
#if (defined(__GNUC__) || defined(__clang__)) && !defined(__TINYC__) && !defined(FIC_NO_POOL) && !defined(FIC_RT_SAN)
#  define FIC_ALWAYS_INLINE __attribute__((always_inline))
#  define FIC_NOINLINE __attribute__((noinline))
#else
#  define FIC_ALWAYS_INLINE
#  define FIC_NOINLINE
#endif

/* cls: allocation size class in 8 byte units (0 = plain malloc), so a free needs no size */
typedef struct fic_hdr { uint32_t rc; uint16_t tag; uint8_t nptr; uint8_t cls; } fic_hdr;
typedef fic_hdr *fic_ref;

/* W1 (docs/WASM-DESIGN.md section 8): the same layout on 64 bit targets and on wasm32 (4 byte pointers and size_t). A C99 check
   (a negative array size when it fails; _Static_assert from C11 on); the checks that need the other types follow them. */
#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
#  define FIC_STATIC_ASSERT(c, name) _Static_assert(c, #name)
#else
#  define FIC_STATIC_ASSERT(c, name) typedef char fic_assert_##name[(c) ? 1 : -1]
#endif
/* a 4 byte word that keeps flat element data at an 8 byte offset when pointers have 4 bytes; empty on 64 bit targets */
#if UINTPTR_MAX == 0xFFFFFFFFu
#  define FIC_PAD32(name) uint32_t name;
#else
#  define FIC_PAD32(name)
#endif
FIC_STATIC_ASSERT(sizeof(fic_hdr) == 8 && offsetof(fic_hdr, tag) == 4 && offsetof(fic_hdr, nptr) == 6 && offsetof(fic_hdr, cls) == 7, hdr_layout);
FIC_STATIC_ASSERT(sizeof(void *) == 8 || sizeof(void *) == 4, ptr_size);
FIC_STATIC_ASSERT(sizeof(size_t) == sizeof(void *) && sizeof(uintptr_t) == sizeof(void *), size_t_is_ptr);
FIC_STATIC_ASSERT(sizeof(void *) <= sizeof(fic_hdr), free_link_fits);       /* a free object keeps the free list link in its header */

#ifndef FIC_MT
#define FIC_IMMORTAL        0x40000000u
#else
#include "fic_mt_base.h"
#include "fic_mt_owner.h"
#endif
#define FIC_TAG_VEC_REF     0xFFFFu   /* a vector (fic_vec) whose elements are references */
#define FIC_TAG_VEC_RAW     0xFFFEu   /* a vector without references */
#define FIC_TAG_CLOSURE     0xFFFDu   /* header, code pointer, nptr captured references, captured scalars */
#define FIC_TAG_PAP         0xFFFCu   /* header, code, fun, mask, nargs, args (words): released through the mask */
#define FIC_TAG_VECTOR      0xFFFBu   /* a Vector (fic_vector, fic_vector.h): flat elements; nptr is 1 when the elements hold references */
#define FIC_TAG_STRING      0xFFF0u   /* header, byte length, length in UTF-16 units, pointer to the bytes, then the bytes and a NUL, or (nptr 1) a view's parent */
#define FIC_TAG_BOX         0xFFF1u   /* a struct held where a single word is needed (an object with the struct flattened) */

/* Int is 64 bit two's complement and wraps: do the arithmetic unsigned. */
#define FIC_ADD64(a, b) ((int64_t)((uint64_t)(a) + (uint64_t)(b)))
#define FIC_MUL64(a, b) ((int64_t)((uint64_t)(a) * (uint64_t)(b)))

#if defined(__GNUC__)
#  define FIC_UNUSED __attribute__((unused))
#else
#  define FIC_UNUSED
#endif

/* RT-PERF2 3: the allocation counters (fic_live_objects, fic_total_allocs) exist only in a build that reads them: FIC_STATS (the report and the
   `live 0` check), FIC_DROP_ALL (the check at the end), FIC_SITES (the allocation sites), FIC_UNBOX_CHECK (the sentinel's count at the end),
   and FIC_COUNT_OBJECTS, which a test program defines before including this file to read the counters itself. Without one of them a build
   does not count: two stores less on every allocation and every free. */
#if defined(FIC_STATS) || defined(FIC_DROP_ALL) || defined(FIC_SITES) || defined(FIC_UNBOX_CHECK) || defined(FIC_COUNT_OBJECTS)
#  define FIC_COUNTING 1
#endif

#ifndef FIC_MT
#ifdef FIC_COUNTING
static size_t fic_live_objects, fic_total_allocs;
#endif
#ifdef FIC_STATS
static size_t fic_n_dup, fic_n_drop, fic_n_free_slow, fic_n_reuse_hit, fic_n_reuse_miss, fic_peak_live;
static size_t fic_n_inplace, fic_n_copied, fic_n_pap_steal, fic_n_clo_steal;   /* S6: array updates in place and copied, partial applications taken apart */
static size_t fic_n_vcopy;          /* V1 (decision D3): updates of a Vector that copied it because it was shared (count above 1) */
#  define FIC_STAT(x) (x)
#else
#  define FIC_STAT(x) ((void)0)
#endif
#else
#include "fic_mt_stats.h"
#endif

/* W2: the distance between the reference words of an object for the generic walks (release, the FIC_DROP_ALL check). Three objects of the
   scheduler (runtime/fic_sched.h) keep references in 8 byte words: a binding { a, b } (tag 0xFFC2), a receive { router, state } (0xFFC5)
   and a mail { next, a, b } (0xFFC8). On a 64 bit target that is the size of a reference; on wasm32 a reference is 4 bytes, so the
   packed walk would read padding (fic_sched.h asserts the offsets). */
#if UINTPTR_MAX == 0xFFFFFFFFu
#  define FIC_KID_STRIDE(o) (((o)->tag == 0xFFC2u || (o)->tag == 0xFFC5u || (o)->tag == 0xFFC8u) ? (size_t)8 : sizeof(fic_ref))
#else
#  define FIC_KID_STRIDE(o) sizeof(fic_ref)
#endif

/* ---- the words of a closure, shared by the closure runtime and the generic drop ---- */
typedef union fic_word { int64_t i; double d; uint32_t c; uint8_t b; fic_ref p; } fic_word;
/* `own` (counted programs only, S7 part 3): the entry of a call that consumes a closure object nobody else holds (it takes the
   captured values out of the object and frees it), or 0.
   `rsig`, `fnr`, `ownr` (CLO-RET, CGen.ClosureRet): the typed entries of a closure that returns a tuple or record, which give the
   C struct; rsig 0: none. An initialiser may stop before them (they are then 0), so that warning is off. */
#if defined(__GNUC__) && !defined(__TINYC__)
#  pragma GCC diagnostic ignored "-Wmissing-field-initializers"
#endif
#ifdef FIC_RC
typedef struct fic_code { void (*fn)(void); unsigned arity; void (*own)(void); unsigned rsig; void (*fnr)(void); void (*ownr)(void); } fic_code;
#define FIC_CODE_OWN0 , 0
#else
typedef struct fic_code { void (*fn)(void); unsigned arity; unsigned rsig; void (*fnr)(void); } fic_code;
#define FIC_CODE_OWN0
#endif
typedef struct fic_clo { fic_hdr h; const fic_code *code; } fic_clo;
typedef struct fic_pap { fic_hdr h; const fic_code *code; fic_ref fun; uint32_t mask; uint32_t nargs; fic_word args[]; } fic_pap;
FIC_STATIC_ASSERT(sizeof(fic_word) == 8, word_size);
FIC_STATIC_ASSERT(offsetof(fic_clo, code) == 8, clo_code);       /* the code pointer right after the header (the generic drop skips it) */
FIC_STATIC_ASSERT(offsetof(fic_pap, args) == 8 + 2 * sizeof(void *) + 8 && offsetof(fic_pap, args) % 8 == 0, pap_args);

/* A case on a value that gcc knows is a static nullary object (8 bytes) contains the field reads of the other constructors
   behind a tag test that is false: dead code, but -Warray-bounds sees the read. */
#if defined(__GNUC__) && !defined(__clang__)
#  pragma GCC diagnostic ignored "-Warray-bounds"
#endif

/* the static nullary objects that runtime C code needs: [] and Nothing-like tags 0 and 1 (generated code defines the others) */
static fic_hdr fic_nul0 FIC_UNUSED = { FIC_IMMORTAL, 0u, 0, 0 };
static fic_hdr fic_nul1 FIC_UNUSED = { FIC_IMMORTAL, 1u, 0, 0 };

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

/* PERF-thp (rev 576): a block of at least 2 MB (a large vector, at creation or growth) is its own mapping, 2 MB aligned and marked
   MADV_HUGEPAGE, so that it gets transparent huge pages when the system's mode is `madvise` (the usual default): a 10^8 element vector
   otherwise takes ~195000 page faults and as many page table entries, which make its creation and its munmap slow (rev 573). The
   mapping is the block's length rounded up to a page, so a block just over 2 MB has one huge page and 4 KB pages after it (no 4 MB
   of resident memory). Its length sits in a 16 byte prefix before the header; the class 1 (never a pool class: those are >= 2,
   and a reuse token needs cls == its class, so a huge block is never reused) tells fic_free_obj and fic_vector_regrow to unmap or
   remap it. Linux on 64 bit x86 and ARM only; macOS, WASM, other systems, ASan (and FIC_NO_POOL) builds and -DFIC_NO_HUGE keep malloc.
   The declarations are given here because -std=c99 hides madvise and mremap (they agree with glibc's and musl's). */
#if defined(__linux__) && (defined(__x86_64__) || defined(__aarch64__)) && !defined(FIC_HAVE_ASAN) && !defined(FIC_NO_POOL) \
    && !defined(FIC_NO_HUGE)
#  define FIC_HUGE 1
#  include <sys/mman.h>
#  include <unistd.h>
#  ifndef MAP_ANONYMOUS
#    define MAP_ANONYMOUS 0x20
#  endif
#  ifndef MADV_HUGEPAGE
#    define MADV_HUGEPAGE 14
#  endif
#  define FIC_MREMAP_MAYMOVE 1
#  define FIC_MREMAP_FIXED   2
extern int madvise(void *, size_t, int);
extern void *mremap(void *, size_t, size_t, int, ...);
#  define FIC_HUGE_MIN   ((size_t)2 << 20)       /* the smallest huge block, and the alignment of its mapping */
#  define FIC_HUGE_PRE   16                      /* the prefix before the header: the mapping's length */
#  define FIC_HUGE_CLS   1
static size_t fic_huge_page;

/* the mapping's length for a block of `bytes`, a whole number of pages */
static size_t fic_huge_len(size_t bytes) {
#ifndef FIC_MT
  if (fic_huge_page == 0) { long ps = sysconf(_SC_PAGESIZE); fic_huge_page = ps > 0 ? (size_t)ps : 4096; }
  if (bytes > SIZE_MAX / 2) abort();
  return (bytes + FIC_HUGE_PRE + fic_huge_page - 1) & ~(fic_huge_page - 1);
#else
  size_t pg = __atomic_load_n(&fic_huge_page, __ATOMIC_RELAXED);     /* MT: any thread may set it first, always to the same value */
  if (pg == 0) { long ps = sysconf(_SC_PAGESIZE); pg = ps > 0 ? (size_t)ps : 4096; __atomic_store_n(&fic_huge_page, pg, __ATOMIC_RELAXED); }
  if (bytes > SIZE_MAX / 2) abort();
  return (bytes + FIC_HUGE_PRE + pg - 1) & ~(pg - 1);
#endif
}

/* a fresh mapping of len bytes (whole pages) at a 2 MB boundary: map len + 2 MB, give back the head and the tail */
static char *fic_huge_reserve(size_t len) {
  size_t span = len + FIC_HUGE_MIN;
  char *m = (char *)mmap(NULL, span, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0), *a;
  if (m == (char *)MAP_FAILED) return NULL;
  a = (char *)(((uintptr_t)m + FIC_HUGE_MIN - 1) & ~(uintptr_t)(FIC_HUGE_MIN - 1));
  if (a > m) munmap(m, (size_t)(a - m));
  if (m + span > a + len) munmap(a + len, (size_t)(m + span - (a + len)));
  return a;
}

/* the header of a new huge block of `bytes` (cls set), or NULL when the system has no memory */
static fic_hdr *fic_huge_alloc(size_t bytes) {
  size_t len = fic_huge_len(bytes);
  char *a = fic_huge_reserve(len);
  if (a == NULL) return NULL;
  madvise(a, len, MADV_HUGEPAGE);              /* advice only: a failure leaves 4 KB pages */
  *(size_t *)a = len;
  ((fic_hdr *)(a + FIC_HUGE_PRE))->cls = FIC_HUGE_CLS;
  return (fic_hdr *)(a + FIC_HUGE_PRE);
}

static void fic_huge_free(void *o) {
  char *a = (char *)o - FIC_HUGE_PRE;
  munmap(a, *(size_t *)a);
}

/* the block h (a huge one) resized to `bytes`: extended in place when the pages after it are free, else its pages are moved (mremap,
   no copy) to a new 2 MB aligned place; shrinking gives back the tail */
static fic_hdr *fic_huge_resize(fic_hdr *h, size_t bytes) {
  char *a = (char *)h - FIC_HUGE_PRE, *b;
  size_t old = *(size_t *)a, len = fic_huge_len(bytes);
  if (len <= old) {
    if (len < old) { munmap(a + len, old - len); *(size_t *)a = len; }
    return h;
  }
  if (mremap(a, old, len, 0) != MAP_FAILED) b = a;
  else {
    b = fic_huge_reserve(len);
    if (b == NULL) return NULL;
    if (mremap(a, old, len, FIC_MREMAP_MAYMOVE | FIC_MREMAP_FIXED, b) == MAP_FAILED) { munmap(b, len); return NULL; }
  }
  madvise(b, len, MADV_HUGEPAGE);
  *(size_t *)b = len;
  return (fic_hdr *)(b + FIC_HUGE_PRE);
}
#endif

#define FIC_MAX_CLASS  32                       /* the largest pooled object: 32 units of 8 bytes (also the limit of a reuse token, with or without the pool) */
#ifndef FIC_NO_POOL
#ifndef FIC_MT
#define FIC_SLAB_BYTES ((size_t)1 << 20)
static void *fic_free_list[FIC_MAX_CLASS + 1];
#if !defined(FIC_NO_BITMAP_POOL) && !defined(FIC_PAGE) && !defined(FIC_SMALL)
#  define FIC_BITMAP_POOL 1                     /* AL-1: the pool of fic_pool.h, embedded after this file */
static size_t fic_slab_count;
static FIC_NOINLINE void *fic_pool_refill(size_t c);
static void fic_pool_release(void);
#else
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
#else
#include "fic_mt_slab.h"
#include "fic_mt_pool.h"
#endif
#endif

/* ---- FIC_DROP_ALL: a set of the live objects (open addressing, tombstones) ---- */
#ifdef FIC_DROP_ALL
static uintptr_t *fic_reg_tab; static size_t fic_reg_cap, fic_reg_used, fic_reg_count;   /* used = entries and tombstones */
#define FIC_REG_DEAD ((uintptr_t)1)
static size_t fic_reg_hash(uintptr_t p) { uint64_t q = (uint64_t)(p >> 3) * 0x9E3779B97F4A7C15ull; return (size_t)(q >> 20); }   /* W1: 64 bit product on wasm32 too */
static void fic_reg_grow(void) {
  uintptr_t *old = fic_reg_tab; size_t oc = fic_reg_cap, i;
  fic_reg_cap = oc == 0 ? 1024 : (fic_reg_count * 2 >= oc ? oc * 2 : oc);   /* only tombstones: rehash at the same size */
  fic_reg_tab = (uintptr_t *)calloc(fic_reg_cap, sizeof(uintptr_t));
  if (fic_reg_tab == NULL) abort();
  fic_reg_used = 0;
  for (i = 0; i < oc; i++) {
    uintptr_t p = old[i];
    if (p > FIC_REG_DEAD) {
      size_t h = fic_reg_hash(p) & (fic_reg_cap - 1);
      while (fic_reg_tab[h] != 0) h = (h + 1) & (fic_reg_cap - 1);
      fic_reg_tab[h] = p; fic_reg_used++;
    }
  }
  free(old);
}
static void fic_reg_add(void *o) {
  size_t h;
  if ((fic_reg_used + 1) * 2 > fic_reg_cap) fic_reg_grow();
  h = fic_reg_hash((uintptr_t)o) & (fic_reg_cap - 1);
  while (fic_reg_tab[h] > FIC_REG_DEAD) h = (h + 1) & (fic_reg_cap - 1);
  if (fic_reg_tab[h] == 0) fic_reg_used++;
  fic_reg_tab[h] = (uintptr_t)o; fic_reg_count++;
}
static int fic_reg_has(const void *o) {
  size_t h;
  if (fic_reg_cap == 0) return 0;
  h = fic_reg_hash((uintptr_t)o) & (fic_reg_cap - 1);
  while (fic_reg_tab[h] != 0) { if (fic_reg_tab[h] == (uintptr_t)o) return 1; h = (h + 1) & (fic_reg_cap - 1); }
  return 0;
}
static void fic_reg_del(void *o) {
  size_t h = fic_reg_hash((uintptr_t)o) & (fic_reg_cap - 1);
  while (fic_reg_tab[h] != 0) {
    if (fic_reg_tab[h] == (uintptr_t)o) { fic_reg_tab[h] = FIC_REG_DEAD; fic_reg_count--; return; }
    h = (h + 1) & (fic_reg_cap - 1);
  }
  fprintf(stderr, "FIC_DROP_ALL: free of an object that is not live (double free) %p\n", o); abort();
}
#ifndef FIC_MT
#else
#include "fic_mt_dropall.h"
#endif
#endif

/* W1: the byte size n * esize + extra of a buffer or object whose counts are 64 bit. On a 4 byte size_t (wasm32) a size that does
   not fit would wrap to a small allocation that is then overrun; it stops the program as a failed allocation does. */
static inline size_t fic_size(int64_t n, size_t esize, size_t extra) {
#ifndef FIC_MT
  if (n < 0 || (uint64_t)n > (uint64_t)(SIZE_MAX - extra) / (esize != 0 ? esize : 1)) { fflush(stdout); fputs("Ficus: out of memory\n", stderr); abort(); }
#else
  if (n < 0 || (uint64_t)n > (uint64_t)(SIZE_MAX - extra) / (esize != 0 ? esize : 1)) {
#ifdef FIC_MT_EXIT_H                                                 /* T1c-4: a worker may come here: the wait for stdout has a limit */
    fic_mt_crash_flush();
#else
    fflush(stdout);
#endif
    fputs("Ficus: out of memory\n", stderr); abort();
  }
#endif
  return (size_t)n * esize + extra;
}

#ifndef FIC_NO_POOL
/* RT-inline: an object above the pooled classes (huge or malloc'd), out of line, so that the inlined fic_alloc is the pool path only */
static void *fic_alloc_large(size_t bytes) {
  fic_hdr *h;
#ifdef FIC_HUGE
  if (bytes >= FIC_HUGE_MIN) { h = fic_huge_alloc(bytes); if (h == NULL) abort(); return h; }
#endif
  h = (fic_hdr *)malloc(bytes); if (h == NULL) abort(); h->cls = 0;
  return h;
}
#endif

/* WASM-SIZE-1 (docs/notes/WASM-SIZE.md): the inlined allocator is half the code of a WebAssembly page. A page build (FIC_PAGE,
   set by ficus for a release reactor; single-threaded) keeps only the pop of a free list inline and calls the whole allocator when
   the list is empty; with --small (FIC_SMALL too) the allocator is one function. Native and WASI command builds define neither and
   get the allocator inlined as before. */
#if defined(FIC_PAGE) && !defined(FIC_SMALL) && !defined(FIC_NO_POOL) && !defined(FIC_STATS) && !defined(FIC_DROP_ALL)
#  define FIC_ALLOC_SPLIT 1
#endif
#ifndef FIC_MT
#if defined(FIC_SMALL)
static FIC_UNUSED FIC_NOINLINE void *fic_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {
#elif defined(FIC_ALLOC_SPLIT)
static FIC_UNUSED FIC_NOINLINE void *fic_alloc_refill(size_t bytes, uint16_t tag, uint16_t nptr) {
#else
static inline FIC_ALWAYS_INLINE void *fic_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {
#endif
  fic_hdr *h;
  if (nptr > 255) abort();
#ifndef FIC_NO_POOL
  {
    size_t c = (bytes + 7) >> 3;
    if (c < 2) c = 2;
    if (c <= FIC_MAX_CLASS) {
      h = (fic_hdr *)fic_free_list[c];
      if (h != NULL) { fic_free_list[c] = *(void **)h; FIC_UNPOISON((char *)h + 8, c * 8 - 8); }
#ifdef FIC_BITMAP_POOL
      else h = (fic_hdr *)fic_pool_refill(c);
#else
      else { h = (fic_hdr *)fic_bump_alloc(c * 8); FIC_UNPOISON(h, c * 8); }
#endif
      h->cls = (uint8_t)c;
    }
    else h = (fic_hdr *)fic_alloc_large(bytes);
  }
#else
  {                                   /* no pool (ASan): malloc, but the size class is kept so that a reuse token can be checked (S4) */
    size_t c = (bytes + 7) >> 3;
    if (c < 2) c = 2;
    h = (fic_hdr *)malloc(c * 8);
    if (h == NULL) abort();
    h->cls = c <= FIC_MAX_CLASS ? (uint8_t)c : 0;
  }
#endif
  h->rc = 1; h->tag = tag; h->nptr = (uint8_t)nptr;
#ifdef FIC_COUNTING
  fic_live_objects++; fic_total_allocs++;
#endif
#ifdef FIC_STATS
  if (fic_live_objects > fic_peak_live) fic_peak_live = fic_live_objects;
#endif
#ifdef FIC_DROP_ALL
  fic_reg_add(h);
#endif
  return h;
}
#ifdef FIC_ALLOC_SPLIT
static inline FIC_ALWAYS_INLINE void *fic_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {
  size_t c = (bytes + 7) >> 3;
  if (nptr > 255) abort();
  if (c < 2) c = 2;
  if (c <= FIC_MAX_CLASS && fic_free_list[c] != NULL) {
    fic_hdr *h = (fic_hdr *)fic_free_list[c];
    fic_free_list[c] = *(void **)h;
    h->cls = (uint8_t)c; h->rc = 1; h->tag = tag; h->nptr = (uint8_t)nptr;
#ifdef FIC_COUNTING
    fic_live_objects++; fic_total_allocs++;
#endif
    return h;
  }
  return fic_alloc_refill(bytes, tag, nptr);
}
#endif
#else
#include "fic_mt_alloc.h"
#endif

/* R2c-small 6: the allocation of the cells of a long list literal (generated code, Ficus.Mono.CGen.Expr): a call, not the inlined
   allocator, so that the C compiler is not given the whole allocator 22,000 times in one function */
static FIC_UNUSED FIC_NOINLINE void *fic_alloc_cold(size_t bytes, uint16_t tag, uint16_t nptr) { return fic_alloc(bytes, tag, nptr); }

/* S4 reuse: an object built in the cell of a token (the cell of a unique object that was taken apart, of the same size class), or a fresh
   one when the token is NULL (the cell was shared). The class check makes a wrong pairing a miss, never a heap overflow. */
static inline FIC_ALWAYS_INLINE void fic_free_obj(void *o);
static inline FIC_ALWAYS_INLINE void *fic_reuse(void *tok, size_t bytes, uint16_t tag, uint16_t nptr) {
  if (tok != NULL) {
    size_t c = (bytes + 7) >> 3;
    fic_hdr *h = (fic_hdr *)tok;
    if (c < 2) c = 2;
    if (h->cls == c) {
      h->rc = 1; h->tag = tag; h->nptr = (uint8_t)nptr;
      FIC_STAT(fic_n_reuse_hit++);
      return h;
    }
    fic_free_obj(tok);                                  /* a pairing the generator got wrong: not a reuse */
  }
  FIC_STAT(fic_n_reuse_miss++);
  return fic_alloc(bytes, tag, nptr);
}

/* free an object whose count is zero or that was moved out (a reuse token not reused) */
#ifndef FIC_MT
static inline FIC_ALWAYS_INLINE void fic_free_obj(void *o) {
#ifdef FIC_COUNTING
  fic_live_objects--;
#endif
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
      *(void **)o = fic_free_list[c]; fic_free_list[c] = o;
      FIC_POISON((char *)o + 8, (size_t)c * 8 - 8);
      return;
    }
  }
#endif
  free(o);
}
#else
#include "fic_mt_free.h"
#endif

/* ---- counts, the generic drop ---- */
typedef struct fic_vec { fic_hdr h; int64_t len; int64_t cap; size_t esize; FIC_PAD32(pad) unsigned char data[]; } fic_vec;
#define FIC_VEC(r) ((fic_vec *)(r))

/* The Vector of the language (V1, decisions D1 to D8; the operations are in fic_vector.h). Elements are stored flat, `esize` bytes each.
   `desc` is NULL when an element holds no reference (RAW: scalars and structs of scalars); otherwise it lists the byte offsets of the
   reference words inside one element (a single reference: one offset 0; a struct with references: its pointer map), and the drop, the
   copy and the layout check walk exactly those. The header's nptr is 1 when there is a descriptor and 0 when not, so a RAW vector is
   a leaf for the generic drop. */
typedef struct fic_vdesc { uint32_t nref; const uint16_t *off; } fic_vdesc;
typedef struct fic_vector { fic_hdr h; uint32_t esize; uint32_t spare; int64_t len; int64_t cap; const fic_vdesc *desc; FIC_PAD32(pad) unsigned char data[]; } fic_vector;
FIC_STATIC_ASSERT(offsetof(fic_vec, data) == 32 && offsetof(fic_vector, data) == 40, vec_data);   /* element data at an 8 byte offset (W1) */
#define FIC_VECTOR(r) ((fic_vector *)(r))
/* H22-8: the bytes of a Vector object with room for n elements of es bytes. The data is rounded up to a whole number of 8 byte words in
   every allocation (fic_vector_new, the port and FFI vectors, the MT copy), so the word view of a byte vector (Vector.toWord64s,
   runtime/fic_vector_view.h) and Vector.countBits may read the last word whole. The caller has bounded n * es. */
#define FIC_VECTOR_BYTES(n, es) (sizeof(fic_vector) + (((size_t)(n) * (size_t)(es) + 7u) & ~(size_t)7u))

/* The String of the language (UTF-8, never changed once another function has seen it). `data` points to the text, which a NUL follows.
   Two kinds with the same tag (STR-3, docs/notes/STR-3.md):
     nptr 0: the object owns its text: data == bytes, the text and the NUL follow the pointer. Literals too;
     nptr 1: a view (fic_strview): a suffix of the text of `parent`, which is always a string that owns its text. No bytes of its own.
   So the text is always reached through `data`, and no size or address of it follows from the address of the object. `spent` belongs to
   the copy rule of runtime/fic_strview.h. */
typedef struct fic_string { fic_hdr h; int64_t len; int64_t units; char *data; char bytes[]; } fic_string;   /* byte length, length in UTF-16 units (STR-2) */
typedef struct fic_strview { fic_hdr h; int64_t len; int64_t units; char *data; fic_ref parent; int64_t spent; } fic_strview;
#define FIC_STR(r) ((fic_string *)(r))
#define FIC_STRVIEW(r) ((fic_strview *)(r))
FIC_STATIC_ASSERT(offsetof(fic_string, data) == 24 && offsetof(fic_string, bytes) == 24 + sizeof(char *), string_data);
FIC_STATIC_ASSERT(offsetof(fic_strview, len) == offsetof(fic_string, len) && offsetof(fic_strview, units) == offsetof(fic_string, units)
                  && offsetof(fic_strview, data) == offsetof(fic_string, data) && offsetof(fic_strview, parent) == offsetof(fic_string, bytes), strview_parent);

static void fic_free_slow(fic_ref o);

/* a new reference to o: o is not consumed */
#ifndef FIC_MT
static inline FIC_ALWAYS_INLINE fic_ref fic_dup(fic_ref p) {
  FIC_STAT(fic_n_dup++);
#ifdef FIC_CHECK
  if (p->rc >= 0xF0000000u) { fprintf(stderr, "FIC_CHECK: reference count overflow\n"); abort(); }
#endif
  p->rc++;
  return p;
}
/* give up one reference: frees the object (and what only it holds) when it was the last */
static inline FIC_ALWAYS_INLINE void fic_drop(fic_ref p) {
  FIC_STAT(fic_n_drop++);
  if (--p->rc == 0) fic_free_slow(p);
}
/* a shared object (count above 1) loses one count: it cannot die (drop specialization, S4) */
static inline FIC_ALWAYS_INLINE void fic_drop_shared(fic_ref p) { FIC_STAT(fic_n_drop++); p->rc--; }
#else
#include "fic_mt_count.h"
#endif
/* uniqueness: the one owner may update in place */
#ifndef FIC_MT
static inline int fic_is_unique(fic_ref p) { return p->rc == 1; }
#else
static inline int fic_is_unique(fic_ref p) { return FIC_RC_READ(p) == 1; }
#endif
/* free the memory of an object whose fields were moved out (nothing below it is released) */
static inline FIC_ALWAYS_INLINE void fic_free_shell(fic_ref p) { fic_free_obj(p); }

/* Kernel macros (STAGE4-PLAN section 8). FIC_DUP and FIC_DROP count; FIC_MOVE documents that ownership of x passes on
   (no code); FIC_CHECK_UNIQUE(x) is x, and under FIC_CHECK aborts when x is shared. */
/* The kernels of the runtime (fic_closure.h, fic_jsarray.h, ...) follow the ownership convention of STAGE4-PLAN section 8 only in a
   counted program (-DFIC_RC, which the generator defines for `--rc`): without counts nothing may be freed, because a value can be held
   by several owners that do not count. FIC_RC_DUP/FIC_RC_DROP are the counts a kernel adds for itself. */
#ifdef FIC_RC
#  define FIC_RC_DUP(x)  ((void)fic_dup(x))
#  define FIC_RC_DROP(x) fic_drop(x)
#else
#  define FIC_RC_DUP(x)  ((void)0)
#  define FIC_RC_DROP(x) ((void)0)
#endif
/* an owned reference to the empty list (a kernel that builds a list ends it with this) */
static inline fic_ref fic_nil(void) { FIC_RC_DUP((fic_ref)&fic_nul0); return (fic_ref)&fic_nul0; }
#define FIC_DUP(x)  fic_dup(x)
#define FIC_DROP(x) fic_drop(x)
#define FIC_MOVE(x) (x)
#ifdef FIC_CHECK
static inline fic_ref fic_check_unique(fic_ref p, const char *where) {
#ifndef FIC_MT
  if (p->rc != 1) { fprintf(stderr, "FIC_CHECK: %s: object with count %u is not unique\n", where, (unsigned)p->rc); abort(); }
#else
  if (FIC_RC_READ(p) != 1) { fprintf(stderr, "FIC_CHECK: %s: object with count %u is not unique\n", where, (unsigned)FIC_RC_READ(p)); abort(); }
#endif
  return p;
}
#  define FIC_CHECK_UNIQUE(x) fic_check_unique((x), __FILE__)
#else
#  define FIC_CHECK_UNIQUE(x) (x)
#endif

/* A child whose count reaches zero is freed next; the explicit stack holds the earlier dying siblings, so a list of
   lists or a degenerate tree needs no C recursion (STAGE4-PLAN 7.2). The stack grows by realloc and is never shrunk;
   `base` marks the part that belongs to one running drop, so a drop started while another runs is safe. */
#ifndef FIC_MT
static fic_ref *fic_dstack; static size_t fic_dtop, fic_dcap;
#else
static FIC_TLS fic_ref *fic_dstack; static FIC_TLS size_t fic_dtop, fic_dcap;
#endif

static void fic_dpush(fic_ref o) {
  if (fic_dtop == fic_dcap) {
    size_t cap = fic_dcap == 0 ? 256 : fic_dcap * 2;
    fic_ref *s = (fic_ref *)realloc(fic_dstack, cap * sizeof(fic_ref));
    if (s == NULL) abort();
    fic_dstack = s; fic_dcap = cap;
  }
  fic_dstack[fic_dtop++] = o;
}

/* an object without references to release: freed at once when it dies */
static inline int fic_is_leaf(const fic_hdr *k) {
  return k->nptr == 0 && k->tag != FIC_TAG_VEC_REF && k->tag != FIC_TAG_PAP;      /* a raw vector and a string that owns its text have nptr 0; a view has 1 */
}

#ifndef FIC_MT
#define FIC_RELEASE_CHILD(kexpr) do { \
    fic_ref k_ = (kexpr); \
    if (--k_->rc == 0) { \
      if (fic_is_leaf(k_)) fic_free_obj(k_); \
      else { if (next != NULL) fic_dpush(next); next = k_; } \
    } \
  } while (0)

#ifdef FIC_BITMAP_POOL
static FIC_NOINLINE void fic_free_large(fic_ref o, size_t base);
#  ifndef FIC_BULK_N
#    define FIC_BULK_N 4096                     /* AL-1: the objects of one walk that go on the class lists, not counting leaves; the rest is marked in the pages (AL-0: 1024 the same, 16384 worse) */
#  endif
#endif
/* the walk from the dead object o, the body of the drop functions below (a macro, not an inline function: gcc 16 lays the blocks of an inlined
   copy out worse, 6% of binary-trees). base: the bottom of its part of the drop stack; STEP: done at each object that is not a leaf */
#define FIC_FREE_WALK(STEP) \
  for (;;) { \
    fic_ref next = NULL;                           /* continue with the last child that dies */ \
    STEP; \
    /* PERF-free: a plain cell (a tag below the runtime's 0xFFC0 block: the default case below, reference stride one word) with one \
       or two reference fields (a cons cell of scalars or of boxed elements, a tree node) skips the dispatch and the field loop. The \
       same releases and frees in the same order as the default case: a leaf child before its parent, the parent before a dying \
       non-leaf child that is continued with, two dying non-leaf children as next and stack. */ \
    if (o->tag < 0xFFC0u && o->nptr == 1) { \
      fic_ref k = *(fic_ref *)(void *)(o + 1); \
      if (--k->rc == 0) { \
        if (!fic_is_leaf(k)) { fic_free_obj(o); o = k; continue; } \
        fic_free_obj(k); \
      } \
      fic_free_obj(o); \
      goto pop; \
    } \
    if (o->tag < 0xFFC0u && o->nptr == 2) { \
      FIC_RELEASE_CHILD(((fic_ref *)(void *)(o + 1))[0]); \
      FIC_RELEASE_CHILD(((fic_ref *)(void *)(o + 1))[1]); \
    } else \
    switch (o->tag) { \
    case FIC_TAG_VEC_REF: { \
      fic_vec *v = FIC_VEC(o); \
      int64_t i;                                   /* W1: elements are esize apart (a fic_word each, 8 bytes, also on wasm32) */ \
      for (i = 0; i < v->len; i++) FIC_RELEASE_CHILD(*(fic_ref *)(void *)(v->data + (size_t)i * v->esize)); \
      break; } \
    case FIC_TAG_VEC_RAW: \
      break; \
    case FIC_TAG_STRING:                           /* a view: its parent owns its text, so it is a leaf (STR-3) */ \
      if (o->nptr != 0) FIC_RELEASE_CHILD(FIC_STRVIEW(o)->parent); \
      break; \
    case FIC_TAG_VECTOR: { \
      fic_vector *v = FIC_VECTOR(o); \
      const fic_vdesc *d = v->desc; \
      if (d != NULL) { \
        unsigned char *e = v->data; \
        int64_t i; \
        uint32_t k; \
        for (i = 0; i < v->len; i++, e += v->esize) \
          for (k = 0; k < d->nref; k++) FIC_RELEASE_CHILD(*(fic_ref *)(void *)(e + d->off[k])); \
      } \
      break; } \
    case FIC_TAG_PAP: { \
      fic_pap *p = (fic_pap *)o; \
      uint32_t i; \
      FIC_RELEASE_CHILD(p->fun); \
      for (i = 0; i < p->nargs; i++) if ((p->mask >> i) & 1u) FIC_RELEASE_CHILD(p->args[i].p); \
      break; } \
    default: { \
      char *kid = (char *)(o + 1); \
      unsigned i, n = o->nptr; \
      size_t stride = FIC_KID_STRIDE(o); \
      if (o->tag == FIC_TAG_CLOSURE) kid += sizeof(void *);                              /* skip the code pointer */ \
      for (i = 0; i < n; i++) FIC_RELEASE_CHILD(*(fic_ref *)(void *)(kid + i * stride)); \
      break; } \
    } \
    fic_free_obj(o); \
    if (next != NULL) { o = next; continue; } \
  pop: \
    if (fic_dtop > base) o = fic_dstack[--fic_dtop]; \
    else break; \
  }
#ifdef FIC_BITMAP_POOL
static int fic_walk_hist;                         /* AL-1b: the history of the large walks, see fic_pool.h */
static inline int fic_walk_turn(void);
static FIC_NOINLINE void fic_free_plain(fic_ref o, size_t base) { FIC_FREE_WALK((void)0) }
static FIC_NOINLINE void fic_free_counted(fic_ref o) {
  size_t base = fic_dtop, left = FIC_BULK_N;
  FIC_FREE_WALK(if (left-- == 0) { fic_free_large(o, base); return; })
}
static void fic_free_slow(fic_ref o) {            /* o->rc has just reached 0 */
  FIC_STAT(fic_n_free_slow++);
  if (fic_walk_hist != 0 && fic_walk_turn()) fic_free_plain(o, fic_dtop);
  else fic_free_counted(o);
}
#else
static void fic_free_slow(fic_ref o) {            /* o->rc has just reached 0 */
  size_t base = fic_dtop;
  FIC_STAT(fic_n_free_slow++);
  FIC_FREE_WALK((void)0)
}
#endif
#else
#include "fic_mt_drop.h"
#include "fic_mt_bulk.h"
#include "fic_mt_hist.h"
#endif

/* ---- the end of a program: FIC_DROP_ALL check, FIC_STATS report ---- */
#ifdef FIC_DROP_ALL
static size_t fic_check_child(const fic_hdr *o, const void *k, size_t idx) {
  uintptr_t u = (uintptr_t)k;
  if (k != NULL && fic_reg_has(k)) return 0;
  /* a static object is not registered: recognised by its count, but only a 4-byte aligned address of a plausible size is read */
#ifndef FIC_MT
  if (u >= 65536u && (u & 3u) == 0 && (uint64_t)u < ((uint64_t)1 << 47) && ((const fic_hdr *)k)->rc >= FIC_IMMORTAL / 2) return 0;
#else
  if (u >= 65536u && (u & 3u) == 0 && (uint64_t)u < ((uint64_t)1 << 47) && FIC_IS_STATIC((const fic_hdr *)k)) return 0;
#endif
  fprintf(stderr, "FIC_DROP_ALL: object %p tag %u: reference word %zu is %p, not an object\n", (const void *)o, (unsigned)o->tag, idx, k);
  return 1;
}
static size_t fic_check_object(const fic_hdr *o) {
  size_t bad = 0, i;
  switch (o->tag) {
  case FIC_TAG_VEC_REF: {
    const fic_vec *v = (const fic_vec *)o;
    for (i = 0; i < (size_t)v->len; i++) bad += fic_check_child(o, *(fic_ref const *)(const void *)(v->data + i * v->esize), i);
    break; }
  case FIC_TAG_VEC_RAW: break;
  case FIC_TAG_VECTOR: {
    const fic_vector *v = (const fic_vector *)o;
    const fic_vdesc *d = v->desc;
    if (v->len < 0 || v->len > v->cap || v->esize == 0 || (d != NULL) != (o->nptr != 0)) {
      fprintf(stderr, "FIC_DROP_ALL: vector %p: length %lld capacity %lld element size %u\n", (const void *)o, (long long)v->len, (long long)v->cap, (unsigned)v->esize); bad++; break; }
    if (d != NULL) {
      size_t k;
      for (i = 0; i < (size_t)v->len; i++)
        for (k = 0; k < d->nref; k++) bad += fic_check_child(o, *(fic_ref const *)(const void *)(v->data + i * v->esize + d->off[k]), i);
    }
    break; }
  case FIC_TAG_STRING: {
    const fic_string *s = (const fic_string *)o;
    const char *d = s->data;
    int64_t units = 0, j;
    if (o->nptr == 0) { if (d != s->bytes) { fprintf(stderr, "FIC_DROP_ALL: string %p does not point to its own text\n", (const void *)o); bad++; break; } }
    else {                                          /* STR-3: a view ends where the text of its parent ends; the parent is no view */
      const fic_string *p = (const fic_string *)((const fic_strview *)o)->parent;
      if (o->nptr != 1) { fprintf(stderr, "FIC_DROP_ALL: string %p: nptr %u\n", (const void *)o, (unsigned)o->nptr); bad++; break; }
      if (fic_check_child(o, p, 0)) { bad++; break; }
      if (p->h.tag != FIC_TAG_STRING || p->h.nptr != 0 || p->data != p->bytes || s->len < 0 || s->len > p->len || s->units > p->units
          || d != p->data + (p->len - s->len) || ((unsigned char)d[0] & 0xC0u) == 0x80u) {
        fprintf(stderr, "FIC_DROP_ALL: view %p (length %lld) is no suffix of a string that owns its text\n", (const void *)o, (long long)s->len); bad++; break; }
    }
    for (j = 0; j < s->len; j++) units += (((unsigned char)d[j] & 0xC0u) != 0x80u) + ((unsigned char)d[j] >= 0xF0u);
    if (units != s->units || d[s->len] != 0) { fprintf(stderr, "FIC_DROP_ALL: string %p: UTF-16 units %lld cached %lld\n", (const void *)o, (long long)units, (long long)s->units); bad++; }
    break; }
  case FIC_TAG_PAP: {
    const fic_pap *p = (const fic_pap *)o;
    bad += fic_check_child(o, p->fun, 0);
    for (i = 0; i < p->nargs; i++) if ((p->mask >> i) & 1u) bad += fic_check_child(o, p->args[i].p, i + 1);
    break; }
  default: {
    const char *kid = (const char *)(o + 1);
    size_t stride = FIC_KID_STRIDE(o);
    if (o->tag == FIC_TAG_CLOSURE) kid += sizeof(void *);
    for (i = 0; i < o->nptr; i++) bad += fic_check_child(o, *(fic_ref const *)(const void *)(kid + i * stride), i);
    break; }
  }
  return bad;
}
#endif

/* Call at the end of main (generated code does it under FIC_DROP_ALL and FIC_STATS). Returns 0 when everything is fine.
   FIC_DROP_ALL: checks the layout of every live object and frees them all (a leak test of the layout before, or in
   addition to, the counting); a nonzero result means a bad reference word or objects that could not be freed. */
#ifndef FIC_MT
static int fic_shutdown(void) {
  int bad = 0;
#else
#include "fic_mt_cross.h"
#include "fic_mt_end.h"
static int fic_shutdown(void) {
  int bad = 0;
  fic_mt_stats_collect();       /* the counters of the threads that ended */
  fic_mt_stacks_release();      /* this thread's walk and copy stacks (LeakSanitizer) */
  fic_mt_stacks_free();         /* this thread's stacks (fic_main runs on a thread of its own, S6; nothing is dropped below) */
  FIC_MT_OWNER_REPORT();        /* T1c-2: FIC_CHECK's owner faults (fic_mt_owner.h) */
#endif
#ifdef FIC_DROP_ALL
  {
    size_t i, checked = 0, errors = 0;
    for (i = 0; i < fic_reg_cap; i++) if (fic_reg_tab[i] > FIC_REG_DEAD) { errors += fic_check_object((const fic_hdr *)fic_reg_tab[i]); checked++; }
    for (i = 0; i < fic_reg_cap; i++) if (fic_reg_tab[i] > FIC_REG_DEAD) { void *o = (void *)fic_reg_tab[i]; fic_reg_tab[i] = FIC_REG_DEAD; fic_reg_count--; fic_live_objects--;
#ifndef FIC_NO_POOL
      { unsigned c = ((fic_hdr *)o)->cls;
#ifdef FIC_HUGE
        if (c == FIC_HUGE_CLS) { fic_huge_free(o); continue; }
#endif
#ifndef FIC_MT
        if (c != 0) { *(void **)o = fic_free_list[c]; fic_free_list[c] = o; FIC_POISON((char *)o + 8, (size_t)c * 8 - 8); continue; } }
#else
        if (c != 0) { fic_pool_put(o, c); continue; } }
#endif
#endif
      free(o); }
    fprintf(stderr, "FIC_DROP_ALL: %zu objects checked, %zu bad, %zu live after the free\n", checked, errors, fic_live_objects);
    if (errors != 0 || fic_live_objects != 0) bad = 1;
    free(fic_reg_tab); fic_reg_tab = NULL; fic_reg_cap = fic_reg_used = fic_reg_count = 0;
  }
#endif
#ifdef FIC_STATS
  fprintf(stderr, "FIC_STATS: allocs %zu live %zu peak %zu dup %zu drop %zu free_slow %zu reuse_hit %zu reuse_miss %zu inplace %zu copied %zu pap_steal %zu clo_steal %zu vec_copy %zu\n",
          fic_total_allocs, fic_live_objects, fic_peak_live, fic_n_dup, fic_n_drop, fic_n_free_slow, fic_n_reuse_hit, fic_n_reuse_miss,
          fic_n_inplace, fic_n_copied, fic_n_pap_steal, fic_n_clo_steal, fic_n_vcopy);
#ifdef FIC_RC
  if (fic_live_objects != 0) bad = 1;          /* a counted program must have freed everything by now (the globals are dropped first) */
#endif
#endif
  free(fic_dstack); fic_dstack = NULL; fic_dtop = fic_dcap = 0;
  return bad;
}

/* ---- main on a big stack (STAGE4-PLAN 9.3, S6) -----------------------------------------
   A deep recursion that is not a tail call (a fold over a long list written by hand, a deep tree) needs C stack. The generated
   `main` runs the program (`fic_main`) on a thread with a stack of FIC_STACK_MB megabytes (default 1024; address space only, the
   pages are used on demand), where POSIX threads are available; if the thread cannot be made, and on other systems, or with
   -DFIC_NO_BIG_STACK, the program runs on the stack of `main`. Counts stay non-atomic: there is still one thread that runs Ficus
   code. (Windows: the same idea, runtime/fic_win.h.) */
#ifndef FIC_STACK_MB
#  define FIC_STACK_MB 1024
#ifndef FIC_MT
#else
#  define FIC_STACK_DEFAULTED 1                            /* not the user's choice (fic_mt_work.h, the workers' stacks) */
#endif
#endif
#ifndef FIC_STACK_H                                     /* STACK-MSG: fic_stack.h comes first in a program; not in the runtime's own tests */
#  define fic_stack_call(f) (f)()
#  define fic_stack_thread(f, arg) (f)(arg)
#  define FIC_STACK_ATTR(a) ((void)(a))
#endif
#if !defined(FIC_NO_BIG_STACK) && (defined(__unix__) || defined(__APPLE__))
#include <pthread.h>
static int (*fic_main_fn)(void);
static int fic_main_status;
static void *fic_main_thread(void *arg) { (void)arg; fic_main_status = fic_stack_call(fic_main_fn); return NULL; }
static int fic_run_main(int (*f)(void)) {
  pthread_attr_t attr;
  pthread_t thread;
  fic_main_fn = f;
  if (pthread_attr_init(&attr) != 0) return fic_stack_call(f);
  FIC_STACK_ATTR(&attr);
  if (pthread_attr_setstacksize(&attr, (size_t)FIC_STACK_MB << 20) != 0 || pthread_create(&thread, &attr, fic_main_thread, NULL) != 0) {
    pthread_attr_destroy(&attr);
    return fic_stack_call(f);
  }
  pthread_attr_destroy(&attr);
  if (pthread_join(thread, NULL) != 0) return 70;
  return fic_main_status;
}
#elif !defined(FIC_WIN_MAIN)                           /* WIN-1: on Windows fic_run_main is fic_win.h's */
static int fic_run_main(int (*f)(void)) { return fic_stack_call(f); }
#endif

/* ---- vectors (the Array standard library as a Vector) --------------------------------
   Parameters are owned (consumed) unless marked borrowed. An element is passed as a
   pointer to its bytes; for REF vectors the element is a fic_ref and ownership of that
   reference passes to the vector. */

static unsigned char *fic_vec_at(fic_ref v, int64_t i) { return FIC_VEC(v)->data + (size_t)i * FIC_VEC(v)->esize; }

static fic_ref fic_vec_new(int64_t cap, size_t esize, uint16_t tag) {
  fic_vec *v = (fic_vec *)fic_alloc(fic_size(cap, esize, sizeof(fic_vec)), tag, 0);
  v->len = 0; v->cap = cap; v->esize = esize;
  return &v->h;
}

static void fic_vec_dup_elems(fic_ref v, int64_t from, int64_t n) { /* count the copies of references */
  if (v->tag == FIC_TAG_VEC_REF) {
    int64_t i;
    for (i = 0; i < n; i++) fic_dup(*(fic_ref *)fic_vec_at(v, from + i));         /* W1: esize apart, not sizeof(fic_ref) */
  }
}

static fic_ref fic_vec_repeat(int64_t n, const void *x, size_t esize, uint16_t tag) {
  fic_ref v;
  int64_t i;
  if (n <= 0) { if (tag == FIC_TAG_VEC_REF) fic_drop(*(const fic_ref *)x); return fic_vec_new(0, esize, tag); }
  v = fic_vec_new(n, esize, tag);
  for (i = 0; i < n; i++) memcpy(fic_vec_at(v, i), x, esize);
#ifndef FIC_MT
  if (tag == FIC_TAG_VEC_REF) (*(const fic_ref *)x)->rc += (uint32_t)(n - 1);
#else
  if (tag == FIC_TAG_VEC_REF) fic_rc_add(*(const fic_ref *)x, (uint32_t)(n - 1));
#endif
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
#ifndef FIC_MT
  if (v->rc != 1 || p->cap < n) {                               /* grow (amortized doubling) or copy */
    int64_t cap = p->len < 4 ? 4 : 2 * p->len;
    fic_ref r = fic_vec_new(cap, p->esize, v->tag);
    memcpy(FIC_VEC(r)->data, p->data, (size_t)p->len * p->esize);
    FIC_VEC(r)->len = p->len;
    if (v->rc == 1) fic_free_obj(v);                            /* moved: free the shell only */
    else { fic_vec_dup_elems(r, 0, p->len); v->rc--; }
#else
  if (FIC_RC_READ(v) != 1 || p->cap < n) {                               /* grow (amortized doubling) or copy */
    int64_t cap = p->len < 4 ? 4 : 2 * p->len;
    fic_ref r = fic_vec_new(cap, p->esize, v->tag);
    memcpy(FIC_VEC(r)->data, p->data, (size_t)p->len * p->esize);
    FIC_VEC(r)->len = p->len;
    if (FIC_RC_READ(v) == 1) fic_free_obj(v);                            /* moved: free the shell only */
    else { fic_vec_dup_elems(r, 0, p->len); fic_rc_lose(v); }
#endif
    v = r; p = FIC_VEC(v);
  }
  memcpy(fic_vec_at(v, p->len), x, p->esize);
  p->len = n;
  return v;
}

static fic_ref fic_vec_unique(fic_ref v) {                      /* make v safe to update in place */
#ifndef FIC_MT
  if (v->rc == 1) return v;
  { fic_ref c = fic_vec_copy(v); v->rc--; return c; }
#else
  if (FIC_RC_READ(v) == 1) return v;
  { fic_ref c = fic_vec_copy(v); fic_rc_lose(v); return c; }
#endif
}

static fic_ref fic_vec_set(fic_ref v, int64_t i, const void *x) { /* in place when v is unique */
  if (i < 0 || i >= FIC_VEC(v)->len) { if (v->tag == FIC_TAG_VEC_REF) fic_drop(*(const fic_ref *)x); return v; }
#ifndef FIC_MT
  if (v->rc != 1) { fic_ref c = fic_vec_copy(v); v->rc--; v = c; }
#else
  if (FIC_RC_READ(v) != 1) { fic_ref c = fic_vec_copy(v); fic_rc_lose(v); v = c; }
#endif
  if (v->tag == FIC_TAG_VEC_REF) fic_drop(*(fic_ref *)fic_vec_at(v, i));
  memcpy(fic_vec_at(v, i), x, FIC_VEC(v)->esize);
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
#ifndef FIC_MT
  if (a->rc == 1 && pa->cap >= n) {
    r = a;                                                      /* room to grow in place */
  } else {
    r = fic_vec_new(n, pa->esize, a->tag);
    memcpy(FIC_VEC(r)->data, pa->data, (size_t)la * pa->esize);
    if (a->rc == 1) fic_free_obj(a);                            /* moved: free the shell only */
    else { fic_vec_dup_elems(r, 0, la); a->rc--; }
#else
  if (FIC_RC_READ(a) == 1 && pa->cap >= n) {
    r = a;                                                      /* room to grow in place */
  } else {
    r = fic_vec_new(n, pa->esize, a->tag);
    memcpy(FIC_VEC(r)->data, pa->data, (size_t)la * pa->esize);
    if (FIC_RC_READ(a) == 1) fic_free_obj(a);                            /* moved: free the shell only */
    else { fic_vec_dup_elems(r, 0, la); fic_rc_lose(a); }
#endif
    FIC_VEC(r)->len = la;
  }
  memcpy(fic_vec_at(r, la), pb->data, (size_t)pb->len * pb->esize);
  fic_vec_dup_elems(r, la, pb->len);
  FIC_VEC(r)->len = n;
  fic_drop(b);
  return r;
}

#endif
