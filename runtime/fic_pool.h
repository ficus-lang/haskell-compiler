/* fic_pool.h -- AL-1 (docs/notes/AL-1.md): the pool of a single threaded program, with free cells marked in page bitmaps after a large
 * drop, so that they come back in address order. Embedded after fic_rt.h, whose inline paths are those of the plain pool: an allocation
 * pops fic_free_list[c], a free pushes. What differs from the plain pool:
 *   - a slab is sixteen 64 KB pages (64 KB aligned) of one size class each. A page starts with its header: the number of its cells
 *     that are marked free, and a bitmap of one bit per 8 bytes;
 *   - a drop walk (fic_free_slow) that has freed FIC_BULK_N objects goes on in fic_free_bulk, which marks cells in their page's bitmap
 *     instead of pushing them. A page with a marked cell is on the queue of its class;
 *   - an empty class list is refilled (fic_pool_refill, out of line) with up to FIC_REFILL cells in address order: from a queued page,
 *     else fresh ones of the class's current page. A cell is on a class list, or marked, or in use, or not carved yet.
 * -DFIC_NO_BITMAP_POOL gives the plain pool of fic_rt.h, which web page builds (FIC_PAGE, FIC_SMALL) always use; an MT program has the
 * pool of fic_mt_pool.h. */
#if defined(FIC_BITMAP_POOL) && !defined(FIC_MT)
#define FIC_REFILL   64u
#define FIC_PG_BYTES ((size_t)1 << 16)
#define FIC_PG_WORDS (1024u / 8u)               /* 64 KB / 8 bytes / 64 bits */
typedef struct fic_pg {
  void *slab_next, *slab_block;                 /* in the first page of a slab: the chain of the slabs, the malloc'd block */
  struct fic_pg *next;                          /* the queue of the class */
  uint32_t cls, nfree, cur, spare;              /* nfree: the marked cells; cur: the bitmap word the next refill starts at */
  uint64_t bits[FIC_PG_WORDS];
} fic_pg;
#define FIC_PG_HEAD ((sizeof(fic_pg) + 63) & ~(size_t)63)
#define FIC_PG_OF(o) ((fic_pg *)((uintptr_t)(o) & ~(uintptr_t)(FIC_PG_BYTES - 1)))
static fic_pg *fic_pool_slabs, *fic_pool_queue[FIC_MAX_CLASS + 1];
static unsigned char *fic_pool_bump[FIC_MAX_CLASS + 1], *fic_pool_bump_end[FIC_MAX_CLASS + 1];     /* the class's current page */
static unsigned char *fic_pool_pages, *fic_pool_pages_end;           /* the pages of the newest slab that have no class yet */
#ifdef FIC_BULK_STATS
static size_t fic_n_bulk, fic_n_refill_bits, fic_n_refill_fresh;     /* cells marked; cells given out again, and for the first time */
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

/* a new page for class c, all of it fresh; from a new slab when the newest has none left (one page more than the slab, for the alignment:
   it is never touched) */
static void fic_pool_page(size_t c) {
  fic_pg *g;
  if (fic_pool_pages == fic_pool_pages_end) {
    void *block = malloc(FIC_SLAB_BYTES + FIC_PG_BYTES);
    if (block == NULL) abort();
    fic_pool_pages = (unsigned char *)(((uintptr_t)block + FIC_PG_BYTES - 1) & ~(uintptr_t)(FIC_PG_BYTES - 1));
    fic_pool_pages_end = fic_pool_pages + FIC_SLAB_BYTES;
    g = (fic_pg *)(void *)fic_pool_pages;
    g->slab_next = fic_pool_slabs; g->slab_block = block; fic_pool_slabs = g; fic_slab_count++;
  }
  g = (fic_pg *)(void *)fic_pool_pages; fic_pool_pages += FIC_PG_BYTES;
  g->next = NULL; g->cls = (uint32_t)c; g->nfree = 0; g->cur = 0; g->spare = 0;
  memset(g->bits, 0, sizeof g->bits);
  fic_pool_bump[c] = (unsigned char *)g + FIC_PG_HEAD; fic_pool_bump_end[c] = (unsigned char *)g + FIC_PG_BYTES;
  FIC_POISON(fic_pool_bump[c], FIC_PG_BYTES - FIC_PG_HEAD);
}

/* the dead cell o of class c marked in its page's bitmap */
static inline void fic_pool_mark(void *o, unsigned c) {
  fic_pg *g = FIC_PG_OF(o);
  size_t i = ((uintptr_t)o & (FIC_PG_BYTES - 1)) >> 3;
  uint64_t bit = (uint64_t)1 << (i & 63);
#ifdef FIC_CHECK
  if (g->cls != c || (g->bits[i >> 6] & bit) != 0) { fprintf(stderr, "FIC_CHECK: pool: a cell freed twice, or of another class than its page\n"); abort(); }
#endif
  g->bits[i >> 6] |= bit;
  if (g->nfree++ == 0) { g->next = fic_pool_queue[c]; fic_pool_queue[c] = g; }
  FIC_BULK_STAT(fic_n_bulk++);
  FIC_POISON(o, (size_t)c * 8);
}

/* up to FIC_REFILL marked cells of the first queued page of class c, linked in address order; the page leaves the queue with its last one */
static void *fic_pool_take(size_t c) {
  fic_pg *g = fic_pool_queue[c];
  void *first = NULL, *last = NULL;
  uint32_t w = g->cur, n = g->nfree < FIC_REFILL ? g->nfree : FIC_REFILL, k = n;
  g->nfree -= n;
  FIC_BULK_STAT(fic_n_refill_bits += n);
  for (;;) {
    uint64_t b = g->bits[w];
    while (b != 0 && k != 0) {
      void *o = (char *)g + (((size_t)w << 6) + fic_pool_ctz(b)) * 8;
      FIC_UNPOISON(o, sizeof(void *));
      if (last == NULL) first = o; else *(void **)last = o;
      last = o; b &= b - 1; k--;
    }
    g->bits[w] = b;
    if (k == 0) break;
    w = w + 1 == FIC_PG_WORDS ? 0 : w + 1;
  }
  g->cur = w;
  *(void **)last = NULL;
  if (g->nfree == 0) { fic_pool_queue[c] = g->next; g->cur = 0; }
  return first;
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

/* a cell for class c, whose list is empty; the rest of what was found goes on the list */
static FIC_NOINLINE void *fic_pool_refill(size_t c) {
  void *h = fic_pool_queue[c] != NULL ? fic_pool_take(c) : fic_pool_fresh(c);
  fic_free_list[c] = *(void **)h;
  FIC_UNPOISON(h, c * 8);
  return h;
}

static void fic_pool_release(void) {            /* give every slab back (all objects must be dead) */
  while (fic_pool_slabs != NULL) { fic_pg *g = fic_pool_slabs; fic_pool_slabs = (fic_pg *)g->slab_next; free(g->slab_block); }
  memset(fic_free_list, 0, sizeof fic_free_list);
  memset(fic_pool_queue, 0, sizeof fic_pool_queue);
  memset(fic_pool_bump, 0, sizeof fic_pool_bump);
  memset(fic_pool_bump_end, 0, sizeof fic_pool_bump_end);
  fic_pool_pages = fic_pool_pages_end = NULL; fic_slab_count = 0;
}

/* fic_free_obj that marks the cell */
static void fic_free_bulk_obj(fic_ref o) {
  unsigned c = o->cls;
#ifdef FIC_COUNTING
  fic_live_objects--;
#endif
#ifdef FIC_DROP_ALL
  fic_reg_del(o);
#endif
  if (c - 2u <= FIC_MAX_CLASS - 2u) { fic_pool_mark(o, c); return; }
#ifdef FIC_HUGE
  if (c == FIC_HUGE_CLS) { fic_huge_free(o); return; }
#endif
  free(o);
}

#define FIC_BULK_CHILD(kexpr) do { \
    fic_ref k_ = (kexpr); \
    if (--k_->rc == 0) { \
      if (fic_is_leaf(k_)) fic_free_bulk_obj(k_); \
      else { if (next != NULL) fic_dpush(next); next = k_; } \
    } \
  } while (0)

/* fic_free_slow goes on here after FIC_BULK_N objects, with the object it is at and the bottom of its part of the drop stack: the
   releases of its general case in the same order */
static FIC_NOINLINE void fic_free_bulk(fic_ref o, size_t base) {
  for (;;) {
    fic_ref next = NULL;
    switch (o->tag) {
    case FIC_TAG_VEC_REF: {
      fic_vec *v = FIC_VEC(o);
      int64_t i;
      for (i = 0; i < v->len; i++) FIC_BULK_CHILD(*(fic_ref *)(void *)(v->data + (size_t)i * v->esize));
      break; }
    case FIC_TAG_VEC_RAW:
      break;
    case FIC_TAG_STRING:
      if (o->nptr != 0) FIC_BULK_CHILD(FIC_STRVIEW(o)->parent);
      break;
    case FIC_TAG_VECTOR: {
      fic_vector *v = FIC_VECTOR(o);
      const fic_vdesc *d = v->desc;
      if (d != NULL) {
        unsigned char *e = v->data;
        int64_t i;
        uint32_t k;
        for (i = 0; i < v->len; i++, e += v->esize)
          for (k = 0; k < d->nref; k++) FIC_BULK_CHILD(*(fic_ref *)(void *)(e + d->off[k]));
      }
      break; }
    case FIC_TAG_PAP: {
      fic_pap *p = (fic_pap *)o;
      uint32_t i;
      FIC_BULK_CHILD(p->fun);
      for (i = 0; i < p->nargs; i++) if ((p->mask >> i) & 1u) FIC_BULK_CHILD(p->args[i].p);
      break; }
    default: {
      char *kid = (char *)(o + 1);
      unsigned i, n = o->nptr;
      size_t stride = FIC_KID_STRIDE(o);
      if (o->tag == FIC_TAG_CLOSURE) kid += sizeof(void *);                              /* skip the code pointer */
      for (i = 0; i < n; i++) FIC_BULK_CHILD(*(fic_ref *)(void *)(kid + i * stride));
      break; }
    }
    fic_free_bulk_obj(o);
    if (next != NULL) { o = next; continue; }
    if (fic_dtop > base) o = fic_dstack[--fic_dtop];
    else break;
  }
}
#endif
