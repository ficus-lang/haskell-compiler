/* fic_mt_slab.h -- T1c-1's heaps and slabs of the MT runtime; AL-2 (docs/notes/AL-2.md): their pages and bitmaps. Not a header of its
 * own: fic_rt.h includes it before fic_mt_pool.h (which has the remote lists and the way back to the system), when FIC_MT is defined.
 *
 * AL-2 is AL-1's pool (fic_pool.h, where the layout is explained) for each thread: a slab is sixteen 64 KB pages of one size class each,
 * with the pages' headers and one bitmap at its start; a drop walk of more than FIC_BULK_N objects marks its cells in the bitmap
 * (fic_mt_bulk.h), as does a drain of more than FIC_BULK_N cells of the remote list; an empty class list is refilled with up to
 * FIC_REFILL cells in address order. The rule for threads: ONLY THE OWNER of a slab reads or writes its page headers and its bitmap, so
 * they need no atomics. Whoever wants to mark a cell tests the owner first; other cells take the path of fic_mt_free.h. What other
 * threads read of a slab is `owner`, on a cache line that nobody writes once the slab is in use.
 * -DFIC_NO_BITMAP_POOL gives the pool of T1c-1: cells carved from the slab in the order of the allocations, no bitmaps. */
#if !defined(FIC_NO_BITMAP_POOL) && !defined(FIC_PAGE) && !defined(FIC_SMALL)
#  define FIC_BITMAP_POOL 1
#endif
#define FIC_SLAB_BYTES ((size_t)1 << 20)
#define FIC_SLAB_OF(o) ((fic_slab *)((uintptr_t)(o) & ~(uintptr_t)(FIC_SLAB_BYTES - 1)))
typedef struct fic_heap { void *remote; void *slabs; struct fic_heap *next; size_t nslabs; } fic_heap;
static FIC_TLS void *fic_free_list[FIC_MAX_CLASS + 1];
static FIC_TLS fic_heap *fic_heap_self;             /* NULL until the thread makes its first slab */
static FIC_TLS size_t fic_slab_count;               /* the slabs this thread made */
static fic_heap *fic_heaps; static unsigned char fic_heaps_lock;

static fic_heap *fic_heap_new(void) {
  fic_heap *h = (fic_heap *)calloc(1, sizeof(fic_heap));
  if (h == NULL) abort();
  FIC_MT_LOCK(fic_heaps_lock);
  h->next = fic_heaps; fic_heaps = h;
  FIC_MT_UNLOCK(fic_heaps_lock);
  return h;
}

#ifdef FIC_BITMAP_POOL
#ifndef FIC_BULK_N
#  define FIC_BULK_N 4096                       /* as in fic_rt.h (AL-1) */
#endif
#define FIC_REFILL   64u
#define FIC_PG_BYTES ((size_t)1 << 16)
#define FIC_PG_WORDS 128u                       /* of the bitmap: 64 KB / 8 bytes / 64 bits */
#define FIC_PG_NONE  0xFFFFFFFFu
#define FIC_SLAB_PGS (FIC_SLAB_BYTES / FIC_PG_BYTES)
#define FIC_SLAB_OFF(o) ((uint32_t)((uintptr_t)(o) & (FIC_SLAB_BYTES - 1)))
typedef struct fic_pg {                         /* as in fic_pool.h */
  struct fic_pg *next;
  uint32_t cls, low;
} fic_pg;
typedef struct fic_slab {
  fic_heap *owner;                              /* every thread reads it; written before the first cell of the slab is handed out */
  void *next, *block;                           /* in the first slab of a malloc'd block: the chain of the heap's blocks, and the block */
  unsigned char line[64 - 3 * sizeof(void *)];  /* what follows is the owner's alone */
  fic_pg pg[FIC_SLAB_PGS];
  uint64_t bits[FIC_SLAB_PGS * FIC_PG_WORDS];
} fic_slab;
FIC_STATIC_ASSERT(offsetof(fic_slab, pg) == 64, slab_owner_line);
#define FIC_SLAB_HEAD ((sizeof(fic_slab) + 63) & ~(size_t)63)
static FIC_TLS fic_pg *fic_pool_queue[FIC_MAX_CLASS + 1];
static FIC_TLS unsigned char *fic_pool_bump[FIC_MAX_CLASS + 1], *fic_pool_bump_end[FIC_MAX_CLASS + 1];     /* the class's current page */
static FIC_TLS unsigned char *fic_pool_pages, *fic_pool_pages_end;   /* the pages of the newest block that have no class yet */
#ifdef FIC_BULK_STATS
static FIC_TLS size_t fic_n_bulk, fic_n_refill_bits, fic_n_refill_fresh;
#  define FIC_BULK_STAT(x) (x)
#else
#  define FIC_BULK_STAT(x) ((void)0)
#endif

static inline unsigned fic_pool_ctz(uint64_t w) {
#if defined(__TINYC__)
  unsigned n = 0;
  while ((w & 0xFFu) == 0) { w >>= 8; n += 8; }
  while ((w & 1u) == 0) { w >>= 1; n++; }
  return n;
#else
  return (unsigned)__builtin_ctzll(w);
#endif
}

/* a new block of slabs of this thread's heap, its size as in fic_pool.h; each slab gets its owner here */
static void fic_pool_block(void) {
  size_t n = fic_slab_count / 4, i;
  unsigned char *s;
  void *block;
  if (n < 1) n = 1;
  if (n > 16) n = 16;
  block = malloc((n + 1) * FIC_SLAB_BYTES);
  if (block == NULL && n > 1) { n = 1; block = malloc(2 * FIC_SLAB_BYTES); }
  if (block == NULL) abort();
  if (fic_heap_self == NULL) fic_heap_self = fic_heap_new();
  s = (unsigned char *)(((uintptr_t)block + FIC_SLAB_BYTES - 1) & ~(uintptr_t)(FIC_SLAB_BYTES - 1));
  for (i = 0; i < n; i++) ((fic_slab *)(void *)(s + i * FIC_SLAB_BYTES))->owner = fic_heap_self;
  ((fic_slab *)(void *)s)->next = fic_heap_self->slabs; ((fic_slab *)(void *)s)->block = block; fic_heap_self->slabs = s;
  fic_pool_pages = s; fic_pool_pages_end = s + n * FIC_SLAB_BYTES;
  fic_heap_self->nslabs += n; fic_slab_count += n;
}

/* a new page for class c, all of it fresh */
static void fic_pool_page(size_t c) {
  unsigned char *p;
  fic_slab *s;
  uint32_t i;
  if (fic_pool_pages == fic_pool_pages_end) fic_pool_block();
  p = fic_pool_pages; fic_pool_pages = p + FIC_PG_BYTES;
  s = FIC_SLAB_OF(p); i = FIC_SLAB_OFF(p) >> 16;
  s->pg[i].next = NULL; s->pg[i].cls = (uint32_t)c; s->pg[i].low = FIC_PG_NONE;
  memset(&s->bits[i * FIC_PG_WORDS], 0, FIC_PG_WORDS * sizeof(uint64_t));
  fic_pool_bump[c] = i == 0 ? p + FIC_SLAB_HEAD : p; fic_pool_bump_end[c] = p + FIC_PG_BYTES;
  FIC_POISON(fic_pool_bump[c], (size_t)(fic_pool_bump_end[c] - fic_pool_bump[c]));
}

/* the dead cell o of class c, of a slab of THIS thread, marked in its page's bitmap */
static inline FIC_ALWAYS_INLINE void fic_pool_mark(void *o, unsigned c) {
  fic_slab *s = FIC_SLAB_OF(o);
  uint32_t off = FIC_SLAB_OFF(o), w = off >> 9;
  uint64_t bit = (uint64_t)1 << ((off >> 3) & 63);
  fic_pg *g = &s->pg[off >> 16];
#ifdef FIC_CHECK
  if (g->cls != c || (s->bits[w] & bit) != 0) { fprintf(stderr, "FIC_CHECK: pool: a cell freed twice, or of another class than its page\n"); abort(); }
#endif
  s->bits[w] |= bit;
  if (w < g->low) {
    if (g->low == FIC_PG_NONE) { g->next = fic_pool_queue[c]; fic_pool_queue[c] = g; }
    g->low = w;
  }
  FIC_BULK_STAT(fic_n_bulk++);
  FIC_POISON(o, (size_t)c * 8);
}

/* up to FIC_REFILL marked cells of the first queued page of class c that has any, linked in address order; NULL: there are none. A page
   whose bitmap was read to its end leaves the queue. */
static void *fic_pool_take(size_t c) {
  fic_pg *g;
  while ((g = fic_pool_queue[c]) != NULL) {
    fic_slab *s = FIC_SLAB_OF(g);
    void *first = NULL, *last = NULL;
    uint32_t w = g->low, end = (w | (FIC_PG_WORDS - 1)) + 1, k = FIC_REFILL;
    for (; w < end; w++) {
      uint64_t b = s->bits[w];
      while (b != 0 && k != 0) {
        void *o = (unsigned char *)s + (((size_t)w << 6) + fic_pool_ctz(b)) * 8;
        FIC_UNPOISON(o, sizeof(void *));
        if (last == NULL) first = o; else *(void **)last = o;
        last = o; b &= b - 1; k--;
      }
      s->bits[w] = b;
      if (k == 0) break;                        /* the word may have more */
    }
    if (w == end) { g->low = FIC_PG_NONE; fic_pool_queue[c] = g->next; } else g->low = w;
    if (last != NULL) { *(void **)last = NULL; FIC_BULK_STAT(fic_n_refill_bits += FIC_REFILL - k); return first; }
  }
  return NULL;
}

/* up to FIC_REFILL fresh cells of class c, linked in address order */
static void *fic_pool_fresh(size_t c) {
  size_t n = c * 8, k;
  unsigned char *p, *o;
  if ((size_t)(fic_pool_bump_end[c] - fic_pool_bump[c]) < n) fic_pool_page(c);
  k = (size_t)(fic_pool_bump_end[c] - fic_pool_bump[c]) / n;
  if (k > FIC_REFILL) k = FIC_REFILL;
  FIC_BULK_STAT(fic_n_refill_fresh += k);
  p = o = fic_pool_bump[c]; fic_pool_bump[c] = p + k * n;
  for (; k > 1; k--, o += n) { FIC_UNPOISON(o, sizeof(void *)); *(void **)(void *)o = o + n; }
  FIC_UNPOISON(o, sizeof(void *)); *(void **)(void *)o = NULL;
  return p;
}

/* the thread's own state back to that of a thread without slabs */
static void fic_pool_forget(void) {
  memset(fic_free_list, 0, sizeof fic_free_list);
  memset(fic_pool_queue, 0, sizeof fic_pool_queue);
  memset(fic_pool_bump, 0, sizeof fic_pool_bump);
  memset(fic_pool_bump_end, 0, sizeof fic_pool_bump_end);
  fic_pool_pages = fic_pool_pages_end = NULL; fic_slab_count = 0;
}
#else
typedef struct fic_slab { void *next; fic_heap *owner; void *block; void *spare; } fic_slab;
static FIC_TLS unsigned char *fic_bump, *fic_bump_end;
static void *fic_bump_alloc(size_t n) {
  unsigned char *p;
  if ((size_t)(fic_bump_end - fic_bump) < n) {
    unsigned char *block = (unsigned char *)malloc(2 * FIC_SLAB_BYTES), *slab;
    fic_slab *s;
    if (block == NULL) abort();
    if (fic_heap_self == NULL) fic_heap_self = fic_heap_new();
    slab = (unsigned char *)(((uintptr_t)block + FIC_SLAB_BYTES - 1) & ~(uintptr_t)(FIC_SLAB_BYTES - 1));
    s = (fic_slab *)slab;
    s->next = fic_heap_self->slabs; s->owner = fic_heap_self; s->block = block; s->spare = NULL;
    fic_heap_self->slabs = slab; fic_heap_self->nslabs++; fic_slab_count++;
    fic_bump = slab + sizeof(fic_slab); fic_bump_end = slab + FIC_SLAB_BYTES;
    FIC_POISON(fic_bump, (size_t)(fic_bump_end - fic_bump));
  }
  p = fic_bump; fic_bump += n;
  return p;
}
static void fic_pool_forget(void) {
  memset(fic_free_list, 0, sizeof fic_free_list);
  fic_bump = fic_bump_end = NULL; fic_slab_count = 0;
}
#endif
