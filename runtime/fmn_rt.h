/* fmn_rt.h -- the runtime core of generated Firmiana programs: header, allocator, reference counts, the generic drop,
 * vectors (STAGE4-PLAN slices S0 and S1). Derived from targets/c/fmnrt.h (the sketch the 16 hand written target programs
 * use; that file is not changed). Standard library only, C99. Emitted first by CRuntime.prelude.
 *
 * Value model (decisions file, 5 Nov and rev 113):
 *   - records and tuples are C structs (value semantics); inside a heap object or a closure they are flattened;
 *   - custom types, vectors, strings and closures are heap objects with the 8 byte header {rc, tag, nptr, cls}; the
 *     `nptr` reference words follow the fixed part of the object (the header; for a closure also the code pointer),
 *     then the scalar words. So the drop of an object needs no type information;
 *   - nullary constructors are static immortal objects (one per tag, `fmn_nul<tag>`), never scalars;
 *   - counts are not atomic (single thread). Static objects start at FMN_IMMORTAL and are counted like any other, so
 *     dup and drop have no branch for them and a static object is never "unique";
 *   - FMN_STATS prints counters at fmn_shutdown, FMN_DROP_ALL registers every object and, at fmn_shutdown, checks the
 *     layout of every one (every reference word is an object) and frees them all; FMN_CHECK aborts on count overflow
 *     and on a failed uniqueness check.
 */
#ifndef FMN_RT_H
#define FMN_RT_H

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* RT-PERF1 (part 4): a program built with -mpopcnt (`fmn make` passes it to gcc and clang on x86-64) may use the POPCNT instruction anywhere;
   a processor without it would stop with an illegal instruction. So the program asks the processor once, before main, and ends with one
   sentence when it is missing. Only where the compiler defines __POPCNT__ (the flag, or -march=native and the like); every other build,
   tcc, aarch64 and wasm32 included, has no such check. FMN_NO_POPCNT_CHECK leaves it out. */
#if defined(__POPCNT__) && (defined(__x86_64__) || defined(__i386__)) && defined(__GNUC__) && !defined(__TINYC__) && !defined(FMN_NO_POPCNT_CHECK)
#  include <cpuid.h>
static void fmn_popcnt_check(void) __attribute__((constructor));
static void fmn_popcnt_check(void) {
  unsigned a, b, c, d;
  int have = __get_cpuid(1u, &a, &b, &c, &d) && (c & (1u << 23)) != 0;
#  ifdef FMN_TEST_NO_POPCNT
  have = 0;                                       /* runtime/test_rtperf1_nopopcnt.c: the answer of a processor without it */
#  endif
  if (!have) {
    fputs("This program needs a processor with the POPCNT instruction, and this processor does not have it.\n", stderr);
    exit(1);
  }
}
#endif

/* RT-inline: the hot allocation and release paths are inlined at every site. GCC stops inlining a `static inline` function once the
   translation unit has grown (--param inline-unit-growth), and a large generated program then calls fmn_alloc and fmn_free_obj (LIFT-const:
   +6 %). always_inline for GCC and clang; empty for TinyC and other compilers (plain `static inline`), and empty in the sanitizer
   builds (FMN_NO_POOL: fmn_alloc is malloc there; with -g every instrumented copy made GCC give up the variable tracking of a large
   function: "variable tracking size limit exceeded", a note that the example gates count as a failure). */
#if defined(__SANITIZE_ADDRESS__)
#  define FMN_RT_SAN 1
#elif defined(__has_feature)
#  if __has_feature(address_sanitizer)
#    define FMN_RT_SAN 1
#  endif
#endif
#if (defined(__GNUC__) || defined(__clang__)) && !defined(__TINYC__) && !defined(FMN_NO_POOL) && !defined(FMN_RT_SAN)
#  define FMN_ALWAYS_INLINE __attribute__((always_inline))
#  define FMN_NOINLINE __attribute__((noinline))
#else
#  define FMN_ALWAYS_INLINE
#  define FMN_NOINLINE
#endif

/* ALIAS-1: a struct type of the runtime that is a second type for an object which the generated code (or another part of the runtime) writes
   or reads through its own type: a closure is an fmn_k_* and an fmn_clo, a list cell an fmn_o_* and an fmn_us_cell. C lets a compiler
   assume that accesses through two unrelated struct types never meet; gcc -O2 did (a crash). An access through a type with this mark
   may meet any other, so one mark per pair is enough: it goes to the runtime's type. Every new type of this kind needs it (gate step
   `alias`). TinyC does no such analysis: empty. `fmn make` passes -fno-strict-aliasing as well (terminal/src/CcFlags.hs). */
#if (defined(__GNUC__) || defined(__clang__)) && !defined(__TINYC__)
#  define FMN_ALIAS __attribute__((may_alias))
#else
#  define FMN_ALIAS
#endif

/* cls: allocation size class in 8 byte units (0 = plain malloc), so a free needs no size */
typedef struct fmn_hdr { uint32_t rc; uint16_t tag; uint8_t nptr; uint8_t cls; } fmn_hdr;
typedef fmn_hdr *fmn_ref;

/* W1 (docs/WASM-DESIGN.md section 8): the same layout on 64 bit targets and on wasm32 (4 byte pointers and size_t). A C99 check
   (a negative array size when it fails; _Static_assert from C11 on); the checks that need the other types follow them. */
#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
#  define FMN_STATIC_ASSERT(c, name) _Static_assert(c, #name)
#else
#  define FMN_STATIC_ASSERT(c, name) typedef char fmn_assert_##name[(c) ? 1 : -1]
#endif
/* a 4 byte word that keeps flat element data at an 8 byte offset when pointers have 4 bytes; empty on 64 bit targets */
#if UINTPTR_MAX == 0xFFFFFFFFu
#  define FMN_PAD32(name) uint32_t name;
#else
#  define FMN_PAD32(name)
#endif
FMN_STATIC_ASSERT(sizeof(fmn_hdr) == 8 && offsetof(fmn_hdr, tag) == 4 && offsetof(fmn_hdr, nptr) == 6 && offsetof(fmn_hdr, cls) == 7, hdr_layout);
FMN_STATIC_ASSERT(sizeof(void *) == 8 || sizeof(void *) == 4, ptr_size);
FMN_STATIC_ASSERT(sizeof(size_t) == sizeof(void *) && sizeof(uintptr_t) == sizeof(void *), size_t_is_ptr);
FMN_STATIC_ASSERT(sizeof(void *) <= sizeof(fmn_hdr), free_link_fits);       /* a free object keeps the free list link in its header */

#ifndef FMN_MT
#define FMN_IMMORTAL        0x40000000u
#else
#include "fmn_mt_base.h"
#include "fmn_mt_owner.h"
#endif
#define FMN_TAG_VEC_REF     0xFFFFu   /* a vector (fmn_vec) whose elements are references */
#define FMN_TAG_VEC_RAW     0xFFFEu   /* a vector without references */
#define FMN_TAG_CLOSURE     0xFFFDu   /* header, code pointer, nptr captured references, captured scalars */
#define FMN_TAG_PAP         0xFFFCu   /* header, code, fun, mask, nargs, args (words): released through the mask */
#define FMN_TAG_VECTOR      0xFFFBu   /* a Vector (fmn_vector, fmn_vector.h): flat elements; nptr is 1 when the elements hold references */
#define FMN_TAG_STRING      0xFFF0u   /* header, byte length, length in UTF-16 units, pointer to the bytes, then the bytes and a NUL, or (nptr 1) a view's parent */
#define FMN_TAG_BOX         0xFFF1u   /* a struct held where a single word is needed (an object with the struct flattened) */

/* Int is 64 bit two's complement and wraps: do the arithmetic unsigned. */
#define FMN_ADD64(a, b) ((int64_t)((uint64_t)(a) + (uint64_t)(b)))
#define FMN_MUL64(a, b) ((int64_t)((uint64_t)(a) * (uint64_t)(b)))

#if defined(__GNUC__)
#  define FMN_UNUSED __attribute__((unused))
#else
#  define FMN_UNUSED
#endif

/* RT-PERF2 3: the allocation counters (fmn_live_objects, fmn_total_allocs) exist only in a build that reads them: FMN_STATS (the report and the
   `live 0` check), FMN_DROP_ALL (the check at the end), FMN_SITES (the allocation sites), FMN_UNBOX_CHECK (the sentinel's count at the end),
   and FMN_COUNT_OBJECTS, which a test program defines before including this file to read the counters itself. Without one of them a build
   does not count: two stores less on every allocation and every free. */
#if defined(FMN_STATS) || defined(FMN_DROP_ALL) || defined(FMN_SITES) || defined(FMN_UNBOX_CHECK) || defined(FMN_COUNT_OBJECTS)
#  define FMN_COUNTING 1
#endif

#ifndef FMN_MT
#ifdef FMN_COUNTING
static FMN_UNUSED size_t fmn_live_objects, fmn_total_allocs;
#endif
#ifdef FMN_STATS
static size_t fmn_n_dup, fmn_n_drop, fmn_n_free_slow, fmn_n_reuse_hit, fmn_n_reuse_miss, fmn_peak_live;
static size_t fmn_n_inplace, fmn_n_copied, fmn_n_pap_steal, fmn_n_clo_steal;   /* S6: array updates in place and copied, partial applications taken apart */
static size_t fmn_n_vcopy;          /* V1 (decision D3): updates of a Vector that copied it because it was shared (count above 1) */
#  define FMN_STAT(x) (x)
#else
#  define FMN_STAT(x) ((void)0)
#endif
#else
#include "fmn_mt_stats.h"
#endif

/* W2: the distance between the reference words of an object for the generic walks (release, the FMN_DROP_ALL check). Three objects of the
   scheduler (runtime/fmn_sched.h) keep references in 8 byte words: a binding { a, b } (tag 0xFFC2), a receive { router, state } (0xFFC5)
   and a mail { next, a, b } (0xFFC8). On a 64 bit target that is the size of a reference; on wasm32 a reference is 4 bytes, so the
   packed walk would read padding (fmn_sched.h asserts the offsets). */
#if UINTPTR_MAX == 0xFFFFFFFFu
#  define FMN_KID_STRIDE(o) (((o)->tag == 0xFFC2u || (o)->tag == 0xFFC5u || (o)->tag == 0xFFC8u) ? (size_t)8 : sizeof(fmn_ref))
#else
#  define FMN_KID_STRIDE(o) sizeof(fmn_ref)
#endif

/* ---- the words of a closure, shared by the closure runtime and the generic drop ---- */
typedef union fmn_word { int64_t i; double d; uint32_t c; uint8_t b; fmn_ref p; } fmn_word;
/* `own` (counted programs only, S7 part 3): the entry of a call that consumes a closure object nobody else holds (it takes the
   captured values out of the object and frees it), or 0.
   `rsig`, `fnr`, `ownr` (CLO-RET, CGen.ClosureRet): the typed entries of a closure that returns a tuple or record, which give the
   C struct; rsig 0: none. An initialiser may stop before them (they are then 0), so that warning is off. */
#if defined(__GNUC__) && !defined(__TINYC__)
#  pragma GCC diagnostic ignored "-Wmissing-field-initializers"
#endif
#ifdef FMN_RC
typedef struct fmn_code { void (*fn)(void); unsigned arity; void (*own)(void); unsigned rsig; void (*fnr)(void); void (*ownr)(void); } fmn_code;
#define FMN_CODE_OWN0 , 0
#else
typedef struct fmn_code { void (*fn)(void); unsigned arity; unsigned rsig; void (*fnr)(void); } fmn_code;
#define FMN_CODE_OWN0
#endif
typedef struct FMN_ALIAS fmn_clo { fmn_hdr h; const fmn_code *code; } fmn_clo;
typedef struct fmn_pap { fmn_hdr h; const fmn_code *code; fmn_ref fun; uint32_t mask; uint32_t nargs; fmn_word args[]; } fmn_pap;
FMN_STATIC_ASSERT(sizeof(fmn_word) == 8, word_size);
FMN_STATIC_ASSERT(offsetof(fmn_clo, code) == 8, clo_code);       /* the code pointer right after the header (the generic drop skips it) */
FMN_STATIC_ASSERT(offsetof(fmn_pap, args) == 8 + 2 * sizeof(void *) + 8 && offsetof(fmn_pap, args) % 8 == 0, pap_args);

/* A case on a value that gcc knows is a static nullary object (8 bytes) contains the field reads of the other constructors
   behind a tag test that is false: dead code, but -Warray-bounds sees the read. */
#if defined(__GNUC__) && !defined(__clang__)
#  pragma GCC diagnostic ignored "-Warray-bounds"
#endif

/* the static nullary objects that runtime C code needs: [] and Nothing-like tags 0 and 1 (generated code defines the others) */
static fmn_hdr fmn_nul0 FMN_UNUSED = { FMN_IMMORTAL, 0u, 0, 0 };
static fmn_hdr fmn_nul1 FMN_UNUSED = { FMN_IMMORTAL, 1u, 0, 0 };

/* ALLOC-FIX: the end of a program whose memory is used up: every allocation of an object, of a slab and of the stacks of the drop and the
   crossing comes here when the system gives nothing, and every size that does not fit (fmn_size). Out of line and cold: the callers test
   the result of a system call, never on the path of a free cell. */
#if defined(__GNUC__) && !defined(__TINYC__)
static void fmn_oom(void) __attribute__((noinline, cold, noreturn, unused));
#endif
#ifndef FMN_MT
static void fmn_oom(void) { fflush(stdout); fputs("Firmiana: out of memory\n", stderr); abort(); }
#else
static void fmn_oom(void) {
#ifdef FMN_MT_EXIT_H                                                 /* T1c-4: a worker may come here: the wait for stdout has a limit */
  fmn_mt_crash_flush();
#else
  fflush(stdout);
#endif
  fputs("Firmiana: out of memory\n", stderr); abort();
}
#endif

/* ---- allocator: size classes with free lists (compile with -DFMN_NO_POOL for plain malloc) ----
   Objects up to 256 bytes come from per-size free lists (classes of 8 byte steps, 16..256),
   carved from 1 MB slabs; a freed object goes on the list of its class (the class is in the
   header), so alloc and free are a few instructions and nothing is returned to the system
   until fmn_pool_release(). Larger objects use malloc/free. Under AddressSanitizer the
   free objects are poisoned, so a use after free is still reported.
   Reuse tokens (drop-reuse) are unaffected: a token is a live object of the right class. */
#if defined(__SANITIZE_ADDRESS__)
#  define FMN_HAVE_ASAN 1
#elif defined(__has_feature)
#  if __has_feature(address_sanitizer)
#    define FMN_HAVE_ASAN 1
#  endif
#endif
#ifdef FMN_HAVE_ASAN
#  include <sanitizer/asan_interface.h>
#  define FMN_POISON(p, n)   ASAN_POISON_MEMORY_REGION((p), (n))
#  define FMN_UNPOISON(p, n) ASAN_UNPOISON_MEMORY_REGION((p), (n))
#else
#  define FMN_POISON(p, n)   ((void)0)
#  define FMN_UNPOISON(p, n) ((void)0)
#endif

/* PERF-thp (rev 576): a block of at least 2 MB (a large vector, at creation or growth) is its own mapping, 2 MB aligned and marked
   MADV_HUGEPAGE, so that it gets transparent huge pages when the system's mode is `madvise` (the usual default): a 10^8 element vector
   otherwise takes ~195000 page faults and as many page table entries, which make its creation and its munmap slow (rev 573). The
   mapping is the block's length rounded up to a page, so a block just over 2 MB has one huge page and 4 KB pages after it (no 4 MB
   of resident memory). Its length sits in a 16 byte prefix before the header; the class 1 (never a pool class: those are >= 2,
   and a reuse token needs cls == its class, so a huge block is never reused) tells fmn_free_obj and fmn_vector_regrow to unmap or
   remap it. Linux on 64 bit x86 and ARM only; macOS, WASM, other systems, ASan (and FMN_NO_POOL) builds and -DFMN_NO_HUGE keep malloc.
   The declarations are given here because -std=c99 hides madvise and mremap (they agree with glibc's and musl's). */
#if defined(__linux__) && (defined(__x86_64__) || defined(__aarch64__)) && !defined(FMN_HAVE_ASAN) && !defined(FMN_NO_POOL) \
    && !defined(FMN_NO_HUGE)
#  define FMN_HUGE 1
#  include <sys/mman.h>
#  include <unistd.h>
#  ifndef MAP_ANONYMOUS
#    define MAP_ANONYMOUS 0x20
#  endif
#  ifndef MADV_HUGEPAGE
#    define MADV_HUGEPAGE 14
#  endif
#  define FMN_MREMAP_MAYMOVE 1
#  define FMN_MREMAP_FIXED   2
extern int madvise(void *, size_t, int);
extern void *mremap(void *, size_t, size_t, int, ...);
#  define FMN_HUGE_MIN   ((size_t)2 << 20)       /* the smallest huge block, and the alignment of its mapping */
#  define FMN_HUGE_PRE   16                      /* the prefix before the header: the mapping's length */
#  define FMN_HUGE_CLS   1
static size_t fmn_huge_page;

/* the mapping's length for a block of `bytes`, a whole number of pages */
static size_t fmn_huge_len(size_t bytes) {
#ifndef FMN_MT
  if (fmn_huge_page == 0) { long ps = sysconf(_SC_PAGESIZE); fmn_huge_page = ps > 0 ? (size_t)ps : 4096; }
  if (bytes > SIZE_MAX / 2) fmn_oom();
  return (bytes + FMN_HUGE_PRE + fmn_huge_page - 1) & ~(fmn_huge_page - 1);
#else
  size_t pg = __atomic_load_n(&fmn_huge_page, __ATOMIC_RELAXED);     /* MT: any thread may set it first, always to the same value */
  if (pg == 0) { long ps = sysconf(_SC_PAGESIZE); pg = ps > 0 ? (size_t)ps : 4096; __atomic_store_n(&fmn_huge_page, pg, __ATOMIC_RELAXED); }
  if (bytes > SIZE_MAX / 2) fmn_oom();
  return (bytes + FMN_HUGE_PRE + pg - 1) & ~(pg - 1);
#endif
}

/* a fresh mapping of len bytes (whole pages) at a 2 MB boundary: map len + 2 MB, give back the head and the tail */
static char *fmn_huge_reserve(size_t len) {
  size_t span = len + FMN_HUGE_MIN;
  char *m = (char *)mmap(NULL, span, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0), *a;
  if (m == (char *)MAP_FAILED) return NULL;
  a = (char *)(((uintptr_t)m + FMN_HUGE_MIN - 1) & ~(uintptr_t)(FMN_HUGE_MIN - 1));
  if (a > m) munmap(m, (size_t)(a - m));
  if (m + span > a + len) munmap(a + len, (size_t)(m + span - (a + len)));
  return a;
}

/* the header of a new huge block of `bytes` (cls set), or NULL when the system has no memory */
static fmn_hdr *fmn_huge_alloc(size_t bytes) {
  size_t len = fmn_huge_len(bytes);
  char *a = fmn_huge_reserve(len);
  if (a == NULL) return NULL;
  madvise(a, len, MADV_HUGEPAGE);              /* advice only: a failure leaves 4 KB pages */
  *(size_t *)a = len;
  ((fmn_hdr *)(a + FMN_HUGE_PRE))->cls = FMN_HUGE_CLS;
  return (fmn_hdr *)(a + FMN_HUGE_PRE);
}

static void fmn_huge_free(void *o) {
  char *a = (char *)o - FMN_HUGE_PRE;
  munmap(a, *(size_t *)a);
}

/* the block h (a huge one) resized to `bytes`: extended in place when the pages after it are free, else its pages are moved (mremap,
   no copy) to a new 2 MB aligned place; shrinking gives back the tail */
static fmn_hdr *fmn_huge_resize(fmn_hdr *h, size_t bytes) {
  char *a = (char *)h - FMN_HUGE_PRE, *b;
  size_t old = *(size_t *)a, len = fmn_huge_len(bytes);
  if (len <= old) {
    if (len < old) { munmap(a + len, old - len); *(size_t *)a = len; }
    return h;
  }
  if (mremap(a, old, len, 0) != MAP_FAILED) b = a;
  else {
    b = fmn_huge_reserve(len);
    if (b == NULL) return NULL;
    if (mremap(a, old, len, FMN_MREMAP_MAYMOVE | FMN_MREMAP_FIXED, b) == MAP_FAILED) { munmap(b, len); return NULL; }
  }
  madvise(b, len, MADV_HUGEPAGE);
  *(size_t *)b = len;
  return (fmn_hdr *)(b + FMN_HUGE_PRE);
}
#endif

#define FMN_MAX_CLASS  32                       /* the largest pooled object: 32 units of 8 bytes (also the limit of a reuse token, with or without the pool) */
#ifndef FMN_NO_POOL
#ifndef FMN_MT
#define FMN_SLAB_BYTES ((size_t)1 << 20)
static void *fmn_free_list[FMN_MAX_CLASS + 1];
#if !defined(FMN_NO_BITMAP_POOL) && !defined(FMN_PAGE) && !defined(FMN_SMALL)
#  define FMN_BITMAP_POOL 1                     /* AL-1: the pool of fmn_pool.h, embedded after this file */
static size_t fmn_slab_count;
static FMN_NOINLINE void *fmn_pool_refill(size_t c);
static void fmn_pool_release(void);
#else
static unsigned char *fmn_bump, *fmn_bump_end;
static void *fmn_slabs;                         /* chain of slabs: the first word links to the next */
static size_t fmn_slab_count;

static void *fmn_bump_alloc(size_t n) {
  unsigned char *p;
  if ((size_t)(fmn_bump_end - fmn_bump) < n) {
    unsigned char *slab = (unsigned char *)malloc(FMN_SLAB_BYTES);
    if (slab == NULL) fmn_oom();
    *(void **)slab = fmn_slabs; fmn_slabs = slab; fmn_slab_count++;
    fmn_bump = slab + 16; fmn_bump_end = slab + FMN_SLAB_BYTES;
    FMN_POISON(fmn_bump, (size_t)(fmn_bump_end - fmn_bump));
  }
  p = fmn_bump; fmn_bump += n;
  return p;
}
static void fmn_pool_release(void) {            /* give every slab back (all objects must be dead) */
  while (fmn_slabs != NULL) { void *next = *(void **)fmn_slabs; free(fmn_slabs); fmn_slabs = next; }
  memset(fmn_free_list, 0, sizeof fmn_free_list);
  fmn_bump = fmn_bump_end = NULL; fmn_slab_count = 0;
}
#endif
#else
#include "fmn_mt_slab.h"
#include "fmn_mt_pool.h"
#endif
#endif

/* ---- FMN_DROP_ALL: a set of the live objects (open addressing, tombstones) ---- */
#ifdef FMN_DROP_ALL
static uintptr_t *fmn_reg_tab; static size_t fmn_reg_cap, fmn_reg_used, fmn_reg_count;   /* used = entries and tombstones */
#define FMN_REG_DEAD ((uintptr_t)1)
static size_t fmn_reg_hash(uintptr_t p) { uint64_t q = (uint64_t)(p >> 3) * 0x9E3779B97F4A7C15ull; return (size_t)(q >> 20); }   /* W1: 64 bit product on wasm32 too */
static void fmn_reg_grow(void) {
  uintptr_t *old = fmn_reg_tab; size_t oc = fmn_reg_cap, i;
  fmn_reg_cap = oc == 0 ? 1024 : (fmn_reg_count * 2 >= oc ? oc * 2 : oc);   /* only tombstones: rehash at the same size */
  fmn_reg_tab = (uintptr_t *)calloc(fmn_reg_cap, sizeof(uintptr_t));
  if (fmn_reg_tab == NULL) fmn_oom();
  fmn_reg_used = 0;
  for (i = 0; i < oc; i++) {
    uintptr_t p = old[i];
    if (p > FMN_REG_DEAD) {
      size_t h = fmn_reg_hash(p) & (fmn_reg_cap - 1);
      while (fmn_reg_tab[h] != 0) h = (h + 1) & (fmn_reg_cap - 1);
      fmn_reg_tab[h] = p; fmn_reg_used++;
    }
  }
  free(old);
}
static void fmn_reg_add(void *o) {
  size_t h;
  if ((fmn_reg_used + 1) * 2 > fmn_reg_cap) fmn_reg_grow();
  h = fmn_reg_hash((uintptr_t)o) & (fmn_reg_cap - 1);
  while (fmn_reg_tab[h] > FMN_REG_DEAD) h = (h + 1) & (fmn_reg_cap - 1);
  if (fmn_reg_tab[h] == 0) fmn_reg_used++;
  fmn_reg_tab[h] = (uintptr_t)o; fmn_reg_count++;
}
static int fmn_reg_has(const void *o) {
  size_t h;
  if (fmn_reg_cap == 0) return 0;
  h = fmn_reg_hash((uintptr_t)o) & (fmn_reg_cap - 1);
  while (fmn_reg_tab[h] != 0) { if (fmn_reg_tab[h] == (uintptr_t)o) return 1; h = (h + 1) & (fmn_reg_cap - 1); }
  return 0;
}
static void fmn_reg_del(void *o) {
  size_t h = fmn_reg_hash((uintptr_t)o) & (fmn_reg_cap - 1);
  while (fmn_reg_tab[h] != 0) {
    if (fmn_reg_tab[h] == (uintptr_t)o) { fmn_reg_tab[h] = FMN_REG_DEAD; fmn_reg_count--; return; }
    h = (h + 1) & (fmn_reg_cap - 1);
  }
  fprintf(stderr, "FMN_DROP_ALL: free of an object that is not live (double free) %p\n", o); abort();
}
#ifndef FMN_MT
#else
#include "fmn_mt_dropall.h"
#endif
#endif

/* W1: the byte size n * esize + extra of a buffer or object whose counts are 64 bit. On a 4 byte size_t (wasm32) a size that does
   not fit would wrap to a small allocation that is then overrun; it stops the program as a failed allocation does. ALLOC-FIX: 7 bytes less
   than SIZE_MAX, because fmn_alloc and FMN_VECTOR_BYTES round up to 8: the last 7 sizes wrapped there, to a cell of the smallest class */
static inline size_t fmn_size(int64_t n, size_t esize, size_t extra) {
  if (n < 0 || (uint64_t)n > (uint64_t)(SIZE_MAX - 7 - extra) / (esize != 0 ? esize : 1)) fmn_oom();
  return (size_t)n * esize + extra;
}

#ifndef FMN_NO_POOL
/* RT-inline: an object above the pooled classes (huge or malloc'd), out of line, so that the inlined fmn_alloc is the pool path only */
static void *fmn_alloc_large(size_t bytes) {
  fmn_hdr *h;
#ifdef FMN_HUGE
  if (bytes >= FMN_HUGE_MIN) { h = fmn_huge_alloc(bytes); if (h == NULL) fmn_oom(); return h; }
#endif
  h = (fmn_hdr *)malloc(bytes); if (h == NULL) fmn_oom(); h->cls = 0;
  return h;
}
#endif

/* WASM-SIZE-1 (docs/notes/WASM-SIZE.md): the inlined allocator is half the code of a WebAssembly page. A page build (FMN_PAGE,
   set by fmn for a release reactor; single-threaded) keeps only the pop of a free list inline and calls the whole allocator when
   the list is empty; with --small (FMN_SMALL too) the allocator is one function. Native and WASI command builds define neither and
   get the allocator inlined as before. */
#if defined(FMN_PAGE) && !defined(FMN_SMALL) && !defined(FMN_NO_POOL) && !defined(FMN_STATS) && !defined(FMN_DROP_ALL)
#  define FMN_ALLOC_SPLIT 1
#endif
#ifndef FMN_MT
#if defined(FMN_SMALL)
static FMN_UNUSED FMN_NOINLINE void *fmn_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {
#elif defined(FMN_ALLOC_SPLIT)
static FMN_UNUSED FMN_NOINLINE void *fmn_alloc_refill(size_t bytes, uint16_t tag, uint16_t nptr) {
#else
static inline FMN_ALWAYS_INLINE void *fmn_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {
#endif
  fmn_hdr *h;
  if (nptr > 255) abort();
#ifndef FMN_NO_POOL
  {
    size_t c = (bytes + 7) >> 3;
    if (c < 2) c = 2;
    if (c <= FMN_MAX_CLASS) {
      h = (fmn_hdr *)fmn_free_list[c];
      if (h != NULL) { fmn_free_list[c] = *(void **)h; FMN_UNPOISON((char *)h + 8, c * 8 - 8); }
#ifdef FMN_BITMAP_POOL
      else h = (fmn_hdr *)fmn_pool_refill(c);
#else
      else { h = (fmn_hdr *)fmn_bump_alloc(c * 8); FMN_UNPOISON(h, c * 8); }
#endif
      h->cls = (uint8_t)c;
    }
    else h = (fmn_hdr *)fmn_alloc_large(bytes);
  }
#else
  {                                   /* no pool (ASan): malloc, but the size class is kept so that a reuse token can be checked (S4) */
    size_t c = (bytes + 7) >> 3;
    if (c < 2) c = 2;
    h = (fmn_hdr *)malloc(c * 8);
    if (h == NULL) fmn_oom();
    h->cls = c <= FMN_MAX_CLASS ? (uint8_t)c : 0;
  }
#endif
  h->rc = 1; h->tag = tag; h->nptr = (uint8_t)nptr;
#ifdef FMN_COUNTING
  fmn_live_objects++; fmn_total_allocs++;
#endif
#ifdef FMN_STATS
  if (fmn_live_objects > fmn_peak_live) fmn_peak_live = fmn_live_objects;
#endif
#ifdef FMN_DROP_ALL
  fmn_reg_add(h);
#endif
  return h;
}
#ifdef FMN_ALLOC_SPLIT
static inline FMN_ALWAYS_INLINE void *fmn_alloc(size_t bytes, uint16_t tag, uint16_t nptr) {
  size_t c = (bytes + 7) >> 3;
  if (nptr > 255) abort();
  if (c < 2) c = 2;
  if (c <= FMN_MAX_CLASS && fmn_free_list[c] != NULL) {
    fmn_hdr *h = (fmn_hdr *)fmn_free_list[c];
    fmn_free_list[c] = *(void **)h;
    h->cls = (uint8_t)c; h->rc = 1; h->tag = tag; h->nptr = (uint8_t)nptr;
#ifdef FMN_COUNTING
    fmn_live_objects++; fmn_total_allocs++;
#endif
    return h;
  }
  return fmn_alloc_refill(bytes, tag, nptr);
}
#endif
#else
#include "fmn_mt_alloc.h"
#endif

/* R2c-small 6: the allocation of the cells of a long list literal (generated code, Firmiana.Mono.CGen.Expr): a call, not the inlined
   allocator, so that the C compiler is not given the whole allocator 22,000 times in one function */
static FMN_UNUSED FMN_NOINLINE void *fmn_alloc_cold(size_t bytes, uint16_t tag, uint16_t nptr) { return fmn_alloc(bytes, tag, nptr); }

/* S4 reuse: an object built in the cell of a token (the cell of a unique object that was taken apart, of the same size class), or a fresh
   one when the token is NULL (the cell was shared). The class check makes a wrong pairing a miss, never a heap overflow.
   ALIAS-1: the new object may have another struct type than the old one. gcc keeps the order of the reads of the old fields and the stores
   of the new ones: it uses the types only to pass a read over an earlier store, never a store over a read or another store. clang promises no
   such thing, so its builds need -fno-strict-aliasing. FMN_NO_REUSE (firmiana-tests/alias): every token is freed, for TypeSanitizer. */
static inline FMN_ALWAYS_INLINE void fmn_free_obj(void *o);
static inline FMN_ALWAYS_INLINE void *fmn_reuse(void *tok, size_t bytes, uint16_t tag, uint16_t nptr) {
  if (tok != NULL) {
    size_t c = (bytes + 7) >> 3;
    fmn_hdr *h = (fmn_hdr *)tok;
    if (c < 2) c = 2;
#ifdef FMN_NO_REUSE
    c = 0;                                              /* the class of no token */
#endif
    if (h->cls == c) {
      h->rc = 1; h->tag = tag; h->nptr = (uint8_t)nptr;
      FMN_STAT(fmn_n_reuse_hit++);
      return h;
    }
    fmn_free_obj(tok);                                  /* a pairing the generator got wrong: not a reuse */
  }
  FMN_STAT(fmn_n_reuse_miss++);
  return fmn_alloc(bytes, tag, nptr);
}

/* free an object whose count is zero or that was moved out (a reuse token not reused) */
#ifndef FMN_MT
static inline FMN_ALWAYS_INLINE void fmn_free_obj(void *o) {
#ifdef FMN_COUNTING
  fmn_live_objects--;
#endif
#ifdef FMN_DROP_ALL
  fmn_reg_del(o);
#endif
#ifndef FMN_NO_POOL
  {
    unsigned c = ((fmn_hdr *)o)->cls;
#ifdef FMN_HUGE
    if (c == FMN_HUGE_CLS) { fmn_huge_free(o); return; }
#endif
    if (c != 0) {
      *(void **)o = fmn_free_list[c]; fmn_free_list[c] = o;
      FMN_POISON((char *)o + 8, (size_t)c * 8 - 8);
      return;
    }
  }
#endif
  free(o);
}
#else
#include "fmn_mt_free.h"
#endif

/* ---- counts, the generic drop ---- */
typedef struct fmn_vec { fmn_hdr h; int64_t len; int64_t cap; size_t esize; FMN_PAD32(pad) unsigned char data[]; } fmn_vec;
#define FMN_VEC(r) ((fmn_vec *)(r))

/* The Vector of the language (V1, decisions D1 to D8; the operations are in fmn_vector.h). Elements are stored flat, `esize` bytes each.
   `desc` is NULL when an element holds no reference (RAW: scalars and structs of scalars); otherwise it lists the byte offsets of the
   reference words inside one element (a single reference: one offset 0; a struct with references: its pointer map), and the drop, the
   copy and the layout check walk exactly those. The header's nptr is 1 when there is a descriptor and 0 when not, so a RAW vector is
   a leaf for the generic drop. */
typedef struct fmn_vdesc { uint32_t nref; const uint16_t *off; } fmn_vdesc;
typedef struct fmn_vector { fmn_hdr h; uint32_t esize; uint32_t spare; int64_t len; int64_t cap; const fmn_vdesc *desc; FMN_PAD32(pad) unsigned char data[]; } fmn_vector;
FMN_STATIC_ASSERT(offsetof(fmn_vec, data) == 32 && offsetof(fmn_vector, data) == 40, vec_data);   /* element data at an 8 byte offset (W1) */
#define FMN_VECTOR(r) ((fmn_vector *)(r))
/* H22-8: the bytes of a Vector object with room for n elements of es bytes. The data is rounded up to a whole number of 8 byte words in
   every allocation (fmn_vector_new, the port and FFI vectors, the MT copy), so the word view of a byte vector (Vector.toWord64s,
   runtime/fmn_vector_view.h) and Vector.countBits may read the last word whole. The caller has bounded n * es. */
#define FMN_VECTOR_BYTES(n, es) (sizeof(fmn_vector) + (((size_t)(n) * (size_t)(es) + 7u) & ~(size_t)7u))

/* The String of the language (UTF-8, never changed once another function has seen it). `data` points to the text, which a NUL follows.
   Two kinds with the same tag (STR-3, docs/notes/STR-3.md):
     nptr 0: the object owns its text: data == bytes, the text and the NUL follow the pointer. Literals too;
     nptr 1: a view (fmn_strview): a suffix of the text of `parent`, which is always a string that owns its text. No bytes of its own.
   So the text is always reached through `data`, and no size or address of it follows from the address of the object. `spent` belongs to
   the copy rule of runtime/fmn_strview.h. */
typedef struct fmn_string { fmn_hdr h; int64_t len; int64_t units; char *data; char bytes[]; } fmn_string;   /* byte length, length in UTF-16 units (STR-2) */
typedef struct FMN_ALIAS fmn_strview { fmn_hdr h; int64_t len; int64_t units; char *data; fmn_ref parent; int64_t spent; } fmn_strview;
#define FMN_STR(r) ((fmn_string *)(r))
#define FMN_STRVIEW(r) ((fmn_strview *)(r))
FMN_STATIC_ASSERT(offsetof(fmn_string, data) == 24 && offsetof(fmn_string, bytes) == 24 + sizeof(char *), string_data);
FMN_STATIC_ASSERT(offsetof(fmn_strview, len) == offsetof(fmn_string, len) && offsetof(fmn_strview, units) == offsetof(fmn_string, units)
                  && offsetof(fmn_strview, data) == offsetof(fmn_string, data) && offsetof(fmn_strview, parent) == offsetof(fmn_string, bytes), strview_parent);

static void fmn_free_slow(fmn_ref o);

/* a new reference to o: o is not consumed */
#ifndef FMN_MT
static inline FMN_ALWAYS_INLINE fmn_ref fmn_dup(fmn_ref p) {
  FMN_STAT(fmn_n_dup++);
#ifdef FMN_CHECK
  if (p->rc >= 0xF0000000u) { fprintf(stderr, "FMN_CHECK: reference count overflow\n"); abort(); }
#endif
  p->rc++;
  return p;
}
/* give up one reference: frees the object (and what only it holds) when it was the last */
static inline FMN_ALWAYS_INLINE void fmn_drop(fmn_ref p) {
  FMN_STAT(fmn_n_drop++);
  if (--p->rc == 0) fmn_free_slow(p);
}
/* a shared object (count above 1) loses one count: it cannot die (drop specialization, S4) */
static inline FMN_ALWAYS_INLINE void fmn_drop_shared(fmn_ref p) { FMN_STAT(fmn_n_drop++); p->rc--; }
#else
#include "fmn_mt_count.h"
#endif
/* uniqueness: the one owner may update in place */
#ifndef FMN_MT
static inline int fmn_is_unique(fmn_ref p) { return p->rc == 1; }
#else
static inline int fmn_is_unique(fmn_ref p) { return FMN_RC_READ(p) == 1; }
#endif
/* free the memory of an object whose fields were moved out (nothing below it is released) */
static inline FMN_ALWAYS_INLINE void fmn_free_shell(fmn_ref p) { fmn_free_obj(p); }

/* Kernel macros (STAGE4-PLAN section 8). FMN_DUP and FMN_DROP count; FMN_MOVE documents that ownership of x passes on
   (no code); FMN_CHECK_UNIQUE(x) is x, and under FMN_CHECK aborts when x is shared. */
/* The kernels of the runtime (fmn_closure.h, fmn_jsarray.h, ...) follow the ownership convention of STAGE4-PLAN section 8 only in a
   counted program (-DFMN_RC, which the generator defines for `--rc`): without counts nothing may be freed, because a value can be held
   by several owners that do not count. FMN_RC_DUP/FMN_RC_DROP are the counts a kernel adds for itself. */
#ifdef FMN_RC
#  define FMN_RC_DUP(x)  ((void)fmn_dup(x))
#  define FMN_RC_DROP(x) fmn_drop(x)
#else
#  define FMN_RC_DUP(x)  ((void)0)
#  define FMN_RC_DROP(x) ((void)0)
#endif
/* an owned reference to the empty list (a kernel that builds a list ends it with this) */
static inline fmn_ref fmn_nil(void) { FMN_RC_DUP((fmn_ref)&fmn_nul0); return (fmn_ref)&fmn_nul0; }
#define FMN_DUP(x)  fmn_dup(x)
#define FMN_DROP(x) fmn_drop(x)
#define FMN_MOVE(x) (x)
#ifdef FMN_CHECK
static inline fmn_ref fmn_check_unique(fmn_ref p, const char *where) {
#ifndef FMN_MT
  if (p->rc != 1) { fprintf(stderr, "FMN_CHECK: %s: object with count %u is not unique\n", where, (unsigned)p->rc); abort(); }
#else
  if (FMN_RC_READ(p) != 1) { fprintf(stderr, "FMN_CHECK: %s: object with count %u is not unique\n", where, (unsigned)FMN_RC_READ(p)); abort(); }
#endif
  return p;
}
#  define FMN_CHECK_UNIQUE(x) fmn_check_unique((x), __FILE__)
#else
#  define FMN_CHECK_UNIQUE(x) (x)
#endif

/* A child whose count reaches zero is freed next; the explicit stack holds the earlier dying siblings, so a list of
   lists or a degenerate tree needs no C recursion (STAGE4-PLAN 7.2). The stack grows by realloc and is never shrunk;
   `base` marks the part that belongs to one running drop, so a drop started while another runs is safe. */
#ifndef FMN_MT
static fmn_ref *fmn_dstack; static size_t fmn_dtop, fmn_dcap;
#else
static FMN_TLS fmn_ref *fmn_dstack; static FMN_TLS size_t fmn_dtop, fmn_dcap;
#endif

static void fmn_dpush(fmn_ref o) {
  if (fmn_dtop == fmn_dcap) {
    size_t cap = fmn_dcap == 0 ? 256 : fmn_dcap * 2;
    fmn_ref *s = (fmn_ref *)realloc(fmn_dstack, cap * sizeof(fmn_ref));
    if (s == NULL) fmn_oom();
    fmn_dstack = s; fmn_dcap = cap;
  }
  fmn_dstack[fmn_dtop++] = o;
}

/* an object without references to release: freed at once when it dies */
static inline int fmn_is_leaf(const fmn_hdr *k) {
  return k->nptr == 0 && k->tag != FMN_TAG_VEC_REF && k->tag != FMN_TAG_PAP;      /* a raw vector and a string that owns its text have nptr 0; a view has 1 */
}

#ifndef FMN_MT
#define FMN_RELEASE_CHILD(kexpr) do { \
    fmn_ref k_ = (kexpr); \
    if (--k_->rc == 0) { \
      if (fmn_is_leaf(k_)) fmn_free_obj(k_); \
      else { if (next != NULL) fmn_dpush(next); next = k_; } \
    } \
  } while (0)

#ifdef FMN_BITMAP_POOL
static FMN_NOINLINE void fmn_free_large(fmn_ref o, size_t base);
#  ifndef FMN_BULK_N
#    define FMN_BULK_N 4096                     /* AL-1: the objects of one walk that go on the class lists, not counting leaves; the rest is marked in the pages (AL-0: 1024 the same, 16384 worse) */
#  endif
#endif
/* the walk from the dead object o, the body of the drop functions below (a macro, not an inline function: gcc 16 lays the blocks of an inlined
   copy out worse, 6% of binary-trees). base: the bottom of its part of the drop stack; STEP: done at each object that is not a leaf */
#define FMN_FREE_WALK(STEP) \
  for (;;) { \
    fmn_ref next = NULL;                           /* continue with the last child that dies */ \
    STEP; \
    /* PERF-free: a plain cell (a tag below the runtime's 0xFFC0 block: the default case below, reference stride one word) with one \
       or two reference fields (a cons cell of scalars or of boxed elements, a tree node) skips the dispatch and the field loop. The \
       same releases and frees in the same order as the default case: a leaf child before its parent, the parent before a dying \
       non-leaf child that is continued with, two dying non-leaf children as next and stack. */ \
    if (o->tag < 0xFFC0u && o->nptr == 1) { \
      fmn_ref k = *(fmn_ref *)(void *)(o + 1); \
      if (--k->rc == 0) { \
        if (!fmn_is_leaf(k)) { fmn_free_obj(o); o = k; continue; } \
        fmn_free_obj(k); \
      } \
      fmn_free_obj(o); \
      goto pop; \
    } \
    if (o->tag < 0xFFC0u && o->nptr == 2) { \
      FMN_RELEASE_CHILD(((fmn_ref *)(void *)(o + 1))[0]); \
      FMN_RELEASE_CHILD(((fmn_ref *)(void *)(o + 1))[1]); \
    } else \
    switch (o->tag) { \
    case FMN_TAG_VEC_REF: { \
      fmn_vec *v = FMN_VEC(o); \
      int64_t i;                                   /* W1: elements are esize apart (a fmn_word each, 8 bytes, also on wasm32) */ \
      for (i = 0; i < v->len; i++) FMN_RELEASE_CHILD(*(fmn_ref *)(void *)(v->data + (size_t)i * v->esize)); \
      break; } \
    case FMN_TAG_VEC_RAW: \
      break; \
    case FMN_TAG_STRING:                           /* a view: its parent owns its text, so it is a leaf (STR-3) */ \
      if (o->nptr != 0) FMN_RELEASE_CHILD(FMN_STRVIEW(o)->parent); \
      break; \
    case FMN_TAG_VECTOR: { \
      fmn_vector *v = FMN_VECTOR(o); \
      const fmn_vdesc *d = v->desc; \
      if (d != NULL) { \
        unsigned char *e = v->data; \
        int64_t i; \
        uint32_t k; \
        for (i = 0; i < v->len; i++, e += v->esize) \
          for (k = 0; k < d->nref; k++) FMN_RELEASE_CHILD(*(fmn_ref *)(void *)(e + d->off[k])); \
      } \
      break; } \
    case FMN_TAG_PAP: { \
      fmn_pap *p = (fmn_pap *)o; \
      uint32_t i; \
      FMN_RELEASE_CHILD(p->fun); \
      for (i = 0; i < p->nargs; i++) if ((p->mask >> i) & 1u) FMN_RELEASE_CHILD(p->args[i].p); \
      break; } \
    default: { \
      char *kid = (char *)(o + 1); \
      unsigned i, n = o->nptr; \
      size_t stride = FMN_KID_STRIDE(o); \
      if (o->tag == FMN_TAG_CLOSURE) kid += sizeof(void *);                              /* skip the code pointer */ \
      for (i = 0; i < n; i++) FMN_RELEASE_CHILD(*(fmn_ref *)(void *)(kid + i * stride)); \
      break; } \
    } \
    fmn_free_obj(o); \
    if (next != NULL) { o = next; continue; } \
  pop: \
    if (fmn_dtop > base) o = fmn_dstack[--fmn_dtop]; \
    else break; \
  }
#ifdef FMN_BITMAP_POOL
static int fmn_walk_hist;                         /* AL-1b: the history of the large walks, see fmn_pool.h */
static int32_t fmn_walk_left = 1;                 /* AL-3: the walks up to the next turn of the history (then it is 1) or the next look at the class lists, see fmn_pool.h */
static FMN_NOINLINE void fmn_free_turn(fmn_ref o);
static FMN_NOINLINE void fmn_free_plain(fmn_ref o, size_t base) { FMN_FREE_WALK((void)0) }
static FMN_NOINLINE void fmn_free_counted(fmn_ref o) {
  size_t base = fmn_dtop, left = FMN_BULK_N;
  FMN_FREE_WALK(if (left-- == 0) { fmn_free_large(o, base); return; })
}
static void fmn_free_slow(fmn_ref o) {            /* o->rc has just reached 0 */
  FMN_STAT(fmn_n_free_slow++);
  if (--fmn_walk_left != 0) fmn_free_counted(o); else fmn_free_turn(o);
}
#else
static void fmn_free_slow(fmn_ref o) {            /* o->rc has just reached 0 */
  size_t base = fmn_dtop;
  FMN_STAT(fmn_n_free_slow++);
  FMN_FREE_WALK((void)0)
}
#endif
#else
#include "fmn_mt_drop.h"
#include "fmn_mt_bulk.h"
#include "fmn_mt_hist.h"
#include "fmn_mt_look.h"
#endif

/* ---- the end of a program: FMN_DROP_ALL check, FMN_STATS report ---- */
#ifdef FMN_DROP_ALL
static size_t fmn_check_child(const fmn_hdr *o, const void *k, size_t idx) {
  uintptr_t u = (uintptr_t)k;
  if (k != NULL && fmn_reg_has(k)) return 0;
  /* a static object is not registered: recognised by its count, but only a 4-byte aligned address of a plausible size is read */
#ifndef FMN_MT
  if (u >= 65536u && (u & 3u) == 0 && (uint64_t)u < ((uint64_t)1 << 47) && ((const fmn_hdr *)k)->rc >= FMN_IMMORTAL / 2) return 0;
#else
  if (u >= 65536u && (u & 3u) == 0 && (uint64_t)u < ((uint64_t)1 << 47) && FMN_IS_STATIC((const fmn_hdr *)k)) return 0;
#endif
  fprintf(stderr, "FMN_DROP_ALL: object %p tag %u: reference word %zu is %p, not an object\n", (const void *)o, (unsigned)o->tag, idx, k);
  return 1;
}
/* STR-4: a string with room (runtime/fmn_strgrow.h): the text and its NUL lie between the word `cap` and the end of the object */
static int fmn_check_room(const fmn_string *s) {
  const char *lo = s->bytes + sizeof(size_t);
  size_t cap = *(const size_t *)(const void *)s->bytes;
  return s->data >= lo && s->len >= 0 && (size_t)(s->data - lo) + (size_t)s->len <= cap;
}
static size_t fmn_check_object(const fmn_hdr *o) {
  size_t bad = 0, i;
  switch (o->tag) {
  case FMN_TAG_VEC_REF: {
    const fmn_vec *v = (const fmn_vec *)o;
    for (i = 0; i < (size_t)v->len; i++) bad += fmn_check_child(o, *(fmn_ref const *)(const void *)(v->data + i * v->esize), i);
    break; }
  case FMN_TAG_VEC_RAW: break;
  case FMN_TAG_VECTOR: {
    const fmn_vector *v = (const fmn_vector *)o;
    const fmn_vdesc *d = v->desc;
    if (v->len < 0 || v->len > v->cap || v->esize == 0 || (d != NULL) != (o->nptr != 0)) {
      fprintf(stderr, "FMN_DROP_ALL: vector %p: length %lld capacity %lld element size %u\n", (const void *)o, (long long)v->len, (long long)v->cap, (unsigned)v->esize); bad++; break; }
    if (d != NULL) {
      size_t k;
      for (i = 0; i < (size_t)v->len; i++)
        for (k = 0; k < d->nref; k++) bad += fmn_check_child(o, *(fmn_ref const *)(const void *)(v->data + i * v->esize + d->off[k]), i);
    }
    break; }
  case FMN_TAG_STRING: {
    const fmn_string *s = (const fmn_string *)o;
    const char *d = s->data;
    int64_t units = 0, j;
    if (o->nptr == 0) { if (d != s->bytes && !fmn_check_room(s)) { fprintf(stderr, "FMN_DROP_ALL: string %p does not point to its own text\n", (const void *)o); bad++; break; } }
    else {                                          /* STR-3: a view ends where the text of its parent ends; the parent is no view */
      const fmn_string *p = (const fmn_string *)((const fmn_strview *)o)->parent;
      if (o->nptr != 1) { fprintf(stderr, "FMN_DROP_ALL: string %p: nptr %u\n", (const void *)o, (unsigned)o->nptr); bad++; break; }
      if (fmn_check_child(o, p, 0)) { bad++; break; }
      if (p->h.tag != FMN_TAG_STRING || p->h.nptr != 0 || (p->data != p->bytes && !fmn_check_room(p)) || s->len < 0 || s->len > p->len || s->units > p->units
          || d != p->data + (p->len - s->len) || ((unsigned char)d[0] & 0xC0u) == 0x80u) {
        fprintf(stderr, "FMN_DROP_ALL: view %p (length %lld) is no suffix of a string that owns its text\n", (const void *)o, (long long)s->len); bad++; break; }
    }
    for (j = 0; j < s->len; j++) units += (((unsigned char)d[j] & 0xC0u) != 0x80u) + ((unsigned char)d[j] >= 0xF0u);
    if (units != s->units || d[s->len] != 0) { fprintf(stderr, "FMN_DROP_ALL: string %p: UTF-16 units %lld cached %lld\n", (const void *)o, (long long)units, (long long)s->units); bad++; }
    break; }
  case FMN_TAG_PAP: {
    const fmn_pap *p = (const fmn_pap *)o;
    bad += fmn_check_child(o, p->fun, 0);
    for (i = 0; i < p->nargs; i++) if ((p->mask >> i) & 1u) bad += fmn_check_child(o, p->args[i].p, i + 1);
    break; }
  default: {
    const char *kid = (const char *)(o + 1);
    size_t stride = FMN_KID_STRIDE(o);
    if (o->tag == FMN_TAG_CLOSURE) kid += sizeof(void *);
    for (i = 0; i < o->nptr; i++) bad += fmn_check_child(o, *(fmn_ref const *)(const void *)(kid + i * stride), i);
    break; }
  }
  return bad;
}
#endif

/* Call at the end of main (generated code does it under FMN_DROP_ALL and FMN_STATS). Returns 0 when everything is fine.
   FMN_DROP_ALL: checks the layout of every live object and frees them all (a leak test of the layout before, or in
   addition to, the counting); a nonzero result means a bad reference word or objects that could not be freed. */
#ifndef FMN_MT
static int fmn_shutdown(void) {
  int bad = 0;
#else
#include "fmn_mt_cross.h"
#include "fmn_mt_end.h"
static int fmn_shutdown(void) {
  int bad = 0;
  fmn_mt_stats_collect();       /* the counters of the threads that ended */
  fmn_mt_stacks_release();      /* this thread's walk and copy stacks (LeakSanitizer) */
  fmn_mt_stacks_free();         /* this thread's stacks (fmn_main runs on a thread of its own, S6; nothing is dropped below) */
  FMN_MT_OWNER_REPORT();        /* T1c-2: FMN_CHECK's owner faults (fmn_mt_owner.h) */
#endif
#ifdef FMN_DROP_ALL
  {
    size_t i, checked = 0, errors = 0;
    for (i = 0; i < fmn_reg_cap; i++) if (fmn_reg_tab[i] > FMN_REG_DEAD) { errors += fmn_check_object((const fmn_hdr *)fmn_reg_tab[i]); checked++; }
    for (i = 0; i < fmn_reg_cap; i++) if (fmn_reg_tab[i] > FMN_REG_DEAD) { void *o = (void *)fmn_reg_tab[i]; fmn_reg_tab[i] = FMN_REG_DEAD; fmn_reg_count--; fmn_live_objects--;
#ifndef FMN_NO_POOL
      { unsigned c = ((fmn_hdr *)o)->cls;
#ifdef FMN_HUGE
        if (c == FMN_HUGE_CLS) { fmn_huge_free(o); continue; }
#endif
#ifndef FMN_MT
        if (c != 0) { *(void **)o = fmn_free_list[c]; fmn_free_list[c] = o; FMN_POISON((char *)o + 8, (size_t)c * 8 - 8); continue; } }
#else
        if (c != 0) { fmn_pool_put(o, c); continue; } }
#endif
#endif
      free(o); }
    fprintf(stderr, "FMN_DROP_ALL: %zu objects checked, %zu bad, %zu live after the free\n", checked, errors, fmn_live_objects);
    if (errors != 0 || fmn_live_objects != 0) bad = 1;
    free(fmn_reg_tab); fmn_reg_tab = NULL; fmn_reg_cap = fmn_reg_used = fmn_reg_count = 0;
  }
#endif
#ifdef FMN_STATS
  fprintf(stderr, "FMN_STATS: allocs %zu live %zu peak %zu dup %zu drop %zu free_slow %zu reuse_hit %zu reuse_miss %zu inplace %zu copied %zu pap_steal %zu clo_steal %zu vec_copy %zu\n",
          fmn_total_allocs, fmn_live_objects, fmn_peak_live, fmn_n_dup, fmn_n_drop, fmn_n_free_slow, fmn_n_reuse_hit, fmn_n_reuse_miss,
          fmn_n_inplace, fmn_n_copied, fmn_n_pap_steal, fmn_n_clo_steal, fmn_n_vcopy);
#ifdef FMN_RC
  if (fmn_live_objects != 0) bad = 1;          /* a counted program must have freed everything by now (the globals are dropped first) */
#endif
#endif
  free(fmn_dstack); fmn_dstack = NULL; fmn_dtop = fmn_dcap = 0;
  return bad;
}

/* ---- main on a big stack (STAGE4-PLAN 9.3, S6) -----------------------------------------
   A deep recursion that is not a tail call (a fold over a long list written by hand, a deep tree) needs C stack. The generated
   `main` runs the program (`fmn_main`) on a thread with a stack of FMN_STACK_MB megabytes (default 1024; address space only, the
   pages are used on demand), where POSIX threads are available; if the thread cannot be made, and on other systems, or with
   -DFMN_NO_BIG_STACK, the program runs on the stack of `main`. Counts stay non-atomic: there is still one thread that runs Firmiana
   code. (Windows: the same idea, runtime/fmn_win.h.) */
#ifndef FMN_STACK_MB
#  define FMN_STACK_MB 1024
#ifndef FMN_MT
#else
#  define FMN_STACK_DEFAULTED 1                            /* not the user's choice (fmn_mt_work.h, the workers' stacks) */
#endif
#endif
#ifndef FMN_STACK_H                                     /* STACK-MSG: fmn_stack.h comes first in a program; not in the runtime's own tests */
#  define fmn_stack_call(f) (f)()
#  define fmn_stack_thread(f, arg) (f)(arg)
#  define FMN_STACK_ATTR(a) ((void)(a))
#endif
#if !defined(FMN_NO_BIG_STACK) && (defined(__unix__) || defined(__APPLE__))
#include <pthread.h>
static int (*fmn_main_fn)(void);
static int fmn_main_status;
static void *fmn_main_thread(void *arg) { (void)arg; fmn_main_status = fmn_stack_call(fmn_main_fn); return NULL; }
static int fmn_run_main(int (*f)(void)) {
  pthread_attr_t attr;
  pthread_t thread;
  fmn_main_fn = f;
  if (pthread_attr_init(&attr) != 0) return fmn_stack_call(f);
  FMN_STACK_ATTR(&attr);
  if (pthread_attr_setstacksize(&attr, (size_t)FMN_STACK_MB << 20) != 0 || pthread_create(&thread, &attr, fmn_main_thread, NULL) != 0) {
    pthread_attr_destroy(&attr);
    return fmn_stack_call(f);
  }
  pthread_attr_destroy(&attr);
  if (pthread_join(thread, NULL) != 0) return 70;
  return fmn_main_status;
}
#elif !defined(FMN_WIN_MAIN)                           /* WIN-1: on Windows fmn_run_main is fmn_win.h's */
static int fmn_run_main(int (*f)(void)) { return fmn_stack_call(f); }
#endif

/* ---- vectors (the Array standard library as a Vector) --------------------------------
   Parameters are owned (consumed) unless marked borrowed. An element is passed as a
   pointer to its bytes; for REF vectors the element is a fmn_ref and ownership of that
   reference passes to the vector. */

static unsigned char *fmn_vec_at(fmn_ref v, int64_t i) { return FMN_VEC(v)->data + (size_t)i * FMN_VEC(v)->esize; }

static fmn_ref fmn_vec_new(int64_t cap, size_t esize, uint16_t tag) {
  fmn_vec *v = (fmn_vec *)fmn_alloc(fmn_size(cap, esize, sizeof(fmn_vec)), tag, 0);
  v->len = 0; v->cap = cap; v->esize = esize;
  return &v->h;
}

static void fmn_vec_dup_elems(fmn_ref v, int64_t from, int64_t n) { /* count the copies of references */
  if (v->tag == FMN_TAG_VEC_REF) {
    int64_t i;
    for (i = 0; i < n; i++) fmn_dup(*(fmn_ref *)fmn_vec_at(v, from + i));         /* W1: esize apart, not sizeof(fmn_ref) */
  }
}

static fmn_ref fmn_vec_repeat(int64_t n, const void *x, size_t esize, uint16_t tag) {
  fmn_ref v;
  int64_t i;
  if (n <= 0) { if (tag == FMN_TAG_VEC_REF) fmn_drop(*(const fmn_ref *)x); return fmn_vec_new(0, esize, tag); }
  v = fmn_vec_new(n, esize, tag);
  for (i = 0; i < n; i++) memcpy(fmn_vec_at(v, i), x, esize);
#ifndef FMN_MT
  if (tag == FMN_TAG_VEC_REF) (*(const fmn_ref *)x)->rc += (uint32_t)(n - 1);
#else
  if (tag == FMN_TAG_VEC_REF) fmn_rc_add(*(const fmn_ref *)x, (uint32_t)(n - 1));
#endif
  FMN_VEC(v)->len = n;
  return v;
}

static void *fmn_vec_get(fmn_ref v, int64_t i) {                /* borrowed in, borrowed out; NULL = Nothing */
  return (i >= 0 && i < FMN_VEC(v)->len) ? fmn_vec_at(v, i) : NULL;
}

static fmn_ref fmn_vec_copy(fmn_ref v) {                        /* v borrowed */
  fmn_vec *p = FMN_VEC(v);
  fmn_ref c = fmn_vec_new(p->len, p->esize, v->tag);
  memcpy(FMN_VEC(c)->data, p->data, (size_t)p->len * p->esize);
  FMN_VEC(c)->len = p->len;
  fmn_vec_dup_elems(c, 0, p->len);
  return c;
}

static fmn_ref fmn_vec_push(fmn_ref v, const void *x) {         /* append one element; in place when unique with room */
  fmn_vec *p = FMN_VEC(v);
  int64_t n = p->len + 1;
#ifndef FMN_MT
  if (v->rc != 1 || p->cap < n) {                               /* grow (amortized doubling) or copy */
    int64_t cap = p->len < 4 ? 4 : 2 * p->len;
    fmn_ref r = fmn_vec_new(cap, p->esize, v->tag);
    memcpy(FMN_VEC(r)->data, p->data, (size_t)p->len * p->esize);
    FMN_VEC(r)->len = p->len;
    if (v->rc == 1) fmn_free_obj(v);                            /* moved: free the shell only */
    else { fmn_vec_dup_elems(r, 0, p->len); v->rc--; }
#else
  if (FMN_RC_READ(v) != 1 || p->cap < n) {                               /* grow (amortized doubling) or copy */
    int64_t cap = p->len < 4 ? 4 : 2 * p->len;
    fmn_ref r = fmn_vec_new(cap, p->esize, v->tag);
    memcpy(FMN_VEC(r)->data, p->data, (size_t)p->len * p->esize);
    FMN_VEC(r)->len = p->len;
    if (FMN_RC_READ(v) == 1) fmn_free_obj(v);                            /* moved: free the shell only */
    else { fmn_vec_dup_elems(r, 0, p->len); fmn_rc_lose(v); }
#endif
    v = r; p = FMN_VEC(v);
  }
  memcpy(fmn_vec_at(v, p->len), x, p->esize);
  p->len = n;
  return v;
}

static fmn_ref fmn_vec_unique(fmn_ref v) {                      /* make v safe to update in place */
#ifndef FMN_MT
  if (v->rc == 1) return v;
  { fmn_ref c = fmn_vec_copy(v); v->rc--; return c; }
#else
  if (FMN_RC_READ(v) == 1) return v;
  { fmn_ref c = fmn_vec_copy(v); fmn_rc_lose(v); return c; }
#endif
}

static fmn_ref fmn_vec_set(fmn_ref v, int64_t i, const void *x) { /* in place when v is unique */
  if (i < 0 || i >= FMN_VEC(v)->len) { if (v->tag == FMN_TAG_VEC_REF) fmn_drop(*(const fmn_ref *)x); return v; }
#ifndef FMN_MT
  if (v->rc != 1) { fmn_ref c = fmn_vec_copy(v); v->rc--; v = c; }
#else
  if (FMN_RC_READ(v) != 1) { fmn_ref c = fmn_vec_copy(v); fmn_rc_lose(v); v = c; }
#endif
  if (v->tag == FMN_TAG_VEC_REF) fmn_drop(*(fmn_ref *)fmn_vec_at(v, i));
  memcpy(fmn_vec_at(v, i), x, FMN_VEC(v)->esize);
  return v;
}

static int64_t fmn_vec_index(int64_t i, int64_t len) {          /* Array.slice index rule */
  int64_t p = i < 0 ? len + i : i;
  return p < 0 ? 0 : (p > len ? len : p);
}

static fmn_ref fmn_vec_slice(fmn_ref v, int64_t from, int64_t to) { /* v borrowed */
  fmn_vec *p = FMN_VEC(v);
  int64_t a = fmn_vec_index(from, p->len), b = fmn_vec_index(to, p->len);
  fmn_ref r;
  if (a > b) a = b;
  r = fmn_vec_new(b - a, p->esize, v->tag);
  memcpy(FMN_VEC(r)->data, fmn_vec_at(v, a), (size_t)(b - a) * p->esize);
  FMN_VEC(r)->len = b - a;
  fmn_vec_dup_elems(r, 0, b - a);
  return r;
}

static fmn_ref fmn_vec_append(fmn_ref a, fmn_ref b) {           /* consumes both */
  fmn_vec *pa = FMN_VEC(a), *pb = FMN_VEC(b);
  int64_t la = pa->len, n = pa->len + pb->len;
  fmn_ref r;
#ifndef FMN_MT
  if (a->rc == 1 && pa->cap >= n) {
    r = a;                                                      /* room to grow in place */
  } else {
    r = fmn_vec_new(n, pa->esize, a->tag);
    memcpy(FMN_VEC(r)->data, pa->data, (size_t)la * pa->esize);
    if (a->rc == 1) fmn_free_obj(a);                            /* moved: free the shell only */
    else { fmn_vec_dup_elems(r, 0, la); a->rc--; }
#else
  if (FMN_RC_READ(a) == 1 && pa->cap >= n) {
    r = a;                                                      /* room to grow in place */
  } else {
    r = fmn_vec_new(n, pa->esize, a->tag);
    memcpy(FMN_VEC(r)->data, pa->data, (size_t)la * pa->esize);
    if (FMN_RC_READ(a) == 1) fmn_free_obj(a);                            /* moved: free the shell only */
    else { fmn_vec_dup_elems(r, 0, la); fmn_rc_lose(a); }
#endif
    FMN_VEC(r)->len = la;
  }
  memcpy(fmn_vec_at(r, la), pb->data, (size_t)pb->len * pb->esize);
  fmn_vec_dup_elems(r, la, pb->len);
  FMN_VEC(r)->len = n;
  fmn_drop(b);
  return r;
}

#endif
