/* fmn_mt_slab.h -- T1c-1's heaps and slabs of the MT runtime; AL-2 (docs/notes/AL-2.md): their pages and bitmaps. Not a header of its
 * own: fmn_rt.h includes it before fmn_mt_pool.h (which has the remote lists and the way back to the system), when FMN_MT is defined.
 *
 * AL-2 is AL-1's pool (fmn_pool.h, where the layout is explained) for each thread: a slab is sixteen 64 KB pages of one size class each,
 * with the pages' headers and one bitmap at its start; a drop walk of more than FMN_BULK_N objects marks its cells in the bitmap
 * (fmn_mt_bulk.h), as does a drain of more than FMN_BULK_N cells of the remote list; an empty class list is refilled with up to
 * FMN_REFILL cells in address order. The rule for threads: ONLY THE OWNER of a slab reads or writes its page headers and its bitmap, so
 * they need no atomics. Whoever wants to mark a cell tests the owner first; other cells take the path of fmn_mt_free.h. What other
 * threads read of a slab is `owner`, on a cache line that nobody writes once the slab is in use.
 * -DFMN_NO_BITMAP_POOL gives the pool of T1c-1: cells carved from the slab in the order of the allocations, no bitmaps. */
#if !defined(FMN_NO_BITMAP_POOL) && !defined(FMN_PAGE) && !defined(FMN_SMALL)
#  define FMN_BITMAP_POOL 1
#endif
#define FMN_SLAB_BYTES ((size_t)1 << 20)
#define FMN_SLAB_OF(o) ((fmn_slab *)((uintptr_t)(o) & ~(uintptr_t)(FMN_SLAB_BYTES - 1)))
typedef struct fmn_heap { void *remote; void *slabs; struct fmn_heap *next; size_t nslabs; } fmn_heap;
static FMN_TLS void *fmn_free_list[FMN_MAX_CLASS + 1];
static FMN_TLS fmn_heap *fmn_heap_self;             /* NULL until the thread makes its first slab */
static FMN_TLS size_t fmn_slab_count;               /* the slabs this thread made */
static fmn_heap *fmn_heaps; static unsigned char fmn_heaps_lock;

static fmn_heap *fmn_heap_new(void) {
  fmn_heap *h = (fmn_heap *)calloc(1, sizeof(fmn_heap));
  if (h == NULL) fmn_oom();
  FMN_MT_LOCK(fmn_heaps_lock);
  h->next = fmn_heaps; fmn_heaps = h;
  FMN_MT_UNLOCK(fmn_heaps_lock);
  return h;
}

#ifdef FMN_BITMAP_POOL
#ifndef FMN_BULK_N
#  define FMN_BULK_N 4096                       /* as in fmn_rt.h (AL-1) */
#endif
#define FMN_REFILL   64u
#define FMN_PG_BYTES ((size_t)1 << 16)
#define FMN_PG_WORDS 128u                       /* of the bitmap: 64 KB / 8 bytes / 64 bits */
#define FMN_PG_NONE  0xFFFFFFFFu
#define FMN_SLAB_PGS (FMN_SLAB_BYTES / FMN_PG_BYTES)
#define FMN_SLAB_OFF(o) ((uint32_t)((uintptr_t)(o) & (FMN_SLAB_BYTES - 1)))
typedef struct fmn_pg {                         /* as in fmn_pool.h */
  struct fmn_pg *next;
  uint32_t cls, low;
} fmn_pg;
typedef struct fmn_slab {
  fmn_heap *owner;                              /* every thread reads it; written before the first cell of the slab is handed out */
  void *next, *block;                           /* in the first slab of a malloc'd block: the chain of the heap's blocks, and the block */
  unsigned char line[64 - 3 * sizeof(void *)];  /* what follows is the owner's alone */
  fmn_pg pg[FMN_SLAB_PGS];
  uint64_t bits[FMN_SLAB_PGS * FMN_PG_WORDS];
} fmn_slab;
FMN_STATIC_ASSERT(offsetof(fmn_slab, pg) == 64, slab_owner_line);
#define FMN_SLAB_HEAD ((sizeof(fmn_slab) + 63) & ~(size_t)63)
static FMN_TLS fmn_pg *fmn_pool_queue[FMN_MAX_CLASS + 1];
static FMN_TLS unsigned char *fmn_pool_bump[FMN_MAX_CLASS + 1], *fmn_pool_bump_end[FMN_MAX_CLASS + 1];     /* the class's current page */
static FMN_TLS unsigned char *fmn_pool_pages, *fmn_pool_pages_end;   /* the pages of the newest block that have no class yet */
#ifdef FMN_BULK_STATS
static FMN_TLS size_t fmn_n_bulk, fmn_n_refill_bits, fmn_n_refill_fresh;
#  define FMN_BULK_STAT(x) (x)
#else
#  define FMN_BULK_STAT(x) ((void)0)
#endif

static inline unsigned fmn_pool_ctz(uint64_t w) {
#if defined(__TINYC__)
  unsigned n = 0;
  while ((w & 0xFFu) == 0) { w >>= 8; n += 8; }
  while ((w & 1u) == 0) { w >>= 1; n++; }
  return n;
#else
  return (unsigned)__builtin_ctzll(w);
#endif
}

/* a new block of slabs of this thread's heap, its size as in fmn_pool.h; each slab gets its owner here */
static void fmn_pool_block(void) {
  size_t n = fmn_slab_count / 4, i;
  unsigned char *s;
  void *block;
  if (n < 1) n = 1;
  if (n > 16) n = 16;
  block = malloc((n + 1) * FMN_SLAB_BYTES);
  if (block == NULL && n > 1) { n = 1; block = malloc(2 * FMN_SLAB_BYTES); }
  if (block == NULL) fmn_oom();
  if (fmn_heap_self == NULL) fmn_heap_self = fmn_heap_new();
  s = (unsigned char *)(((uintptr_t)block + FMN_SLAB_BYTES - 1) & ~(uintptr_t)(FMN_SLAB_BYTES - 1));
  for (i = 0; i < n; i++) ((fmn_slab *)(void *)(s + i * FMN_SLAB_BYTES))->owner = fmn_heap_self;
  ((fmn_slab *)(void *)s)->next = fmn_heap_self->slabs; ((fmn_slab *)(void *)s)->block = block; fmn_heap_self->slabs = s;
  fmn_pool_pages = s; fmn_pool_pages_end = s + n * FMN_SLAB_BYTES;
  fmn_heap_self->nslabs += n; fmn_slab_count += n;
}

/* a new page for class c, all of it fresh */
static void fmn_pool_page(size_t c) {
  unsigned char *p;
  fmn_slab *s;
  uint32_t i;
  if (fmn_pool_pages == fmn_pool_pages_end) fmn_pool_block();
  p = fmn_pool_pages; fmn_pool_pages = p + FMN_PG_BYTES;
  s = FMN_SLAB_OF(p); i = FMN_SLAB_OFF(p) >> 16;
  s->pg[i].next = NULL; s->pg[i].cls = (uint32_t)c; s->pg[i].low = FMN_PG_NONE;
  memset(&s->bits[i * FMN_PG_WORDS], 0, FMN_PG_WORDS * sizeof(uint64_t));
  fmn_pool_bump[c] = i == 0 ? p + FMN_SLAB_HEAD : p; fmn_pool_bump_end[c] = p + FMN_PG_BYTES;
  FMN_POISON(fmn_pool_bump[c], (size_t)(fmn_pool_bump_end[c] - fmn_pool_bump[c]));
}

/* the dead cell o of class c, of a slab of THIS thread, marked in its page's bitmap */
static inline FMN_ALWAYS_INLINE void fmn_pool_mark(void *o, unsigned c) {
  fmn_slab *s = FMN_SLAB_OF(o);
  uint32_t off = FMN_SLAB_OFF(o), w = off >> 9;
  uint64_t bit = (uint64_t)1 << ((off >> 3) & 63);
  fmn_pg *g = &s->pg[off >> 16];
#ifdef FMN_CHECK
  if (g->cls != c || (s->bits[w] & bit) != 0) { fprintf(stderr, "FMN_CHECK: pool: a cell freed twice, or of another class than its page\n"); abort(); }
#endif
  s->bits[w] |= bit;
  if (w < g->low) {
    if (g->low == FMN_PG_NONE) { g->next = fmn_pool_queue[c]; fmn_pool_queue[c] = g; }
    g->low = w;
  }
  FMN_BULK_STAT(fmn_n_bulk++);
  FMN_POISON(o, (size_t)c * 8);
}

/* up to FMN_REFILL marked cells of the first queued page of class c that has any, linked in address order; NULL: there are none. A page
   whose bitmap was read to its end leaves the queue. */
static void *fmn_pool_take(size_t c) {
  fmn_pg *g;
  while ((g = fmn_pool_queue[c]) != NULL) {
    fmn_slab *s = FMN_SLAB_OF(g);
    void *first = NULL, *last = NULL;
    uint32_t w = g->low, end = (w | (FMN_PG_WORDS - 1)) + 1, k = FMN_REFILL;
    for (; w < end; w++) {
      uint64_t b = s->bits[w];
      while (b != 0 && k != 0) {
        void *o = (unsigned char *)s + (((size_t)w << 6) + fmn_pool_ctz(b)) * 8;
        FMN_UNPOISON(o, sizeof(void *));
        if (last == NULL) first = o; else *(void **)last = o;
        last = o; b &= b - 1; k--;
      }
      s->bits[w] = b;
      if (k == 0) break;                        /* the word may have more */
    }
    if (w == end) { g->low = FMN_PG_NONE; fmn_pool_queue[c] = g->next; } else g->low = w;
    if (last != NULL) { *(void **)last = NULL; FMN_BULK_STAT(fmn_n_refill_bits += FMN_REFILL - k); return first; }
  }
  return NULL;
}

/* up to FMN_REFILL fresh cells of class c, linked in address order */
static void *fmn_pool_fresh(size_t c) {
  size_t n = c * 8, k;
  unsigned char *p, *o;
  if ((size_t)(fmn_pool_bump_end[c] - fmn_pool_bump[c]) < n) fmn_pool_page(c);
  k = (size_t)(fmn_pool_bump_end[c] - fmn_pool_bump[c]) / n;
  if (k > FMN_REFILL) k = FMN_REFILL;
  FMN_BULK_STAT(fmn_n_refill_fresh += k);
  p = o = fmn_pool_bump[c]; fmn_pool_bump[c] = p + k * n;
  for (; k > 1; k--, o += n) { FMN_UNPOISON(o, sizeof(void *)); *(void **)(void *)o = o + n; }
  FMN_UNPOISON(o, sizeof(void *)); *(void **)(void *)o = NULL;
  return p;
}

/* the thread's own state back to that of a thread without slabs */
static void fmn_pool_forget(void) {
  memset(fmn_free_list, 0, sizeof fmn_free_list);
  memset(fmn_pool_queue, 0, sizeof fmn_pool_queue);
  memset(fmn_pool_bump, 0, sizeof fmn_pool_bump);
  memset(fmn_pool_bump_end, 0, sizeof fmn_pool_bump_end);
  fmn_pool_pages = fmn_pool_pages_end = NULL; fmn_slab_count = 0;
}
#else
typedef struct fmn_slab { void *next; fmn_heap *owner; void *block; void *spare; } fmn_slab;
static FMN_TLS unsigned char *fmn_bump, *fmn_bump_end;
static void *fmn_bump_alloc(size_t n) {
  unsigned char *p;
  if ((size_t)(fmn_bump_end - fmn_bump) < n) {
    unsigned char *block = (unsigned char *)malloc(2 * FMN_SLAB_BYTES), *slab;
    fmn_slab *s;
    if (block == NULL) fmn_oom();
    if (fmn_heap_self == NULL) fmn_heap_self = fmn_heap_new();
    slab = (unsigned char *)(((uintptr_t)block + FMN_SLAB_BYTES - 1) & ~(uintptr_t)(FMN_SLAB_BYTES - 1));
    s = (fmn_slab *)slab;
    s->next = fmn_heap_self->slabs; s->owner = fmn_heap_self; s->block = block; s->spare = NULL;
    fmn_heap_self->slabs = slab; fmn_heap_self->nslabs++; fmn_slab_count++;
    fmn_bump = slab + sizeof(fmn_slab); fmn_bump_end = slab + FMN_SLAB_BYTES;
    FMN_POISON(fmn_bump, (size_t)(fmn_bump_end - fmn_bump));
  }
  p = fmn_bump; fmn_bump += n;
  return p;
}
static void fmn_pool_forget(void) {
  memset(fmn_free_list, 0, sizeof fmn_free_list);
  fmn_bump = fmn_bump_end = NULL; fmn_slab_count = 0;
}
#endif
