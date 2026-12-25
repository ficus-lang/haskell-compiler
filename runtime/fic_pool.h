/* fic_pool.h -- AL-1 (docs/notes/AL-1.md): the pool of a single threaded program, with free cells marked in page bitmaps after a large
 * drop, so that they come back in address order. Embedded after fic_rt.h, whose inline paths are those of the plain pool: an allocation
 * pops fic_free_list[c], a free pushes. What differs from the plain pool:
 *   - a slab is 1 MB, 1 MB aligned, of sixteen 64 KB pages of one size class each. The slab starts with
 *     its pages' headers and a bitmap of one bit per 8 bytes, for the cells that are marked free. (With a header in every page the hole
 *     of 1 KB in 64 KB of cells doubles the L2 misses of a walk over a large tree: docs/notes/AL-1.md, bintree 15% slower);
 *   - a drop walk (fic_free_slow) that has freed FIC_BULK_N objects goes on in fic_free_bulk, which marks cells in their page's bitmap
 *     instead of pushing them. A page with a marked cell is on the queue of its class;
 *   - an empty class list is refilled (fic_pool_refill, out of line) with up to FIC_REFILL cells in address order: from a queued page,
 *     else fresh ones of the class's current page. A cell is on a class list, or marked, or in use, or not carved yet.
 * -DFIC_NO_BITMAP_POOL gives the plain pool of fic_rt.h, which web page builds (FIC_PAGE, FIC_SMALL) always use; an MT program has the
 * pool of fic_mt_pool.h. */
#if defined(FIC_BITMAP_POOL) && !defined(FIC_MT)
#define FIC_REFILL   64u
#define FIC_PG_BYTES ((size_t)1 << 16)
#define FIC_PG_WORDS 128u                       /* of the bitmap: 64 KB / 8 bytes / 64 bits */
#define FIC_PG_NONE  0xFFFFFFFFu
#define FIC_SLAB_PGS (FIC_SLAB_BYTES / FIC_PG_BYTES)
typedef struct fic_pg {
  struct fic_pg *next;                          /* the queue of the class */
  uint32_t cls, low;                            /* low: the page has no bit before this word of the slab's bitmap; FIC_PG_NONE: no bit at all, and it is not on the queue */
} fic_pg;
typedef struct fic_slab {                       /* the start of a slab, in its first page */
  fic_pg pg[FIC_SLAB_PGS];
  struct fic_slab *next;                        /* in the first slab of a malloc'd block: the chain of the blocks, */
  void *block;                                  /* and the block */
  uint64_t bits[FIC_SLAB_PGS * FIC_PG_WORDS];
} fic_slab;
#define FIC_SLAB_HEAD ((sizeof(fic_slab) + 63) & ~(size_t)63)
#define FIC_SLAB_OF(o) ((fic_slab *)((uintptr_t)(o) & ~(uintptr_t)(FIC_SLAB_BYTES - 1)))
#define FIC_SLAB_OFF(o) ((uint32_t)((uintptr_t)(o) & (FIC_SLAB_BYTES - 1)))
static fic_slab *fic_pool_blocks;
static fic_pg *fic_pool_queue[FIC_MAX_CLASS + 1];
static unsigned char *fic_pool_bump[FIC_MAX_CLASS + 1], *fic_pool_bump_end[FIC_MAX_CLASS + 1];     /* the class's current page */
static unsigned char *fic_pool_pages, *fic_pool_pages_end;           /* the pages of the newest block that have no class yet */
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

/* a new block of slabs: a quarter of what there is, 1 to 16 slabs, and up to one slab for the alignment, which is never touched (so
   that a wasm32 program does not lose half of its address space to it) */
static void fic_pool_block(void) {
  size_t n = fic_slab_count / 4;
  fic_slab *s;
  void *block;
  if (n < 1) n = 1;
  if (n > 16) n = 16;
  block = malloc((n + 1) * FIC_SLAB_BYTES);
  if (block == NULL && n > 1) { n = 1; block = malloc(2 * FIC_SLAB_BYTES); }
  if (block == NULL) abort();
  s = (fic_slab *)(((uintptr_t)block + FIC_SLAB_BYTES - 1) & ~(uintptr_t)(FIC_SLAB_BYTES - 1));
  s->next = fic_pool_blocks; s->block = block; fic_pool_blocks = s;
  fic_pool_pages = (unsigned char *)s; fic_pool_pages_end = fic_pool_pages + n * FIC_SLAB_BYTES;
  fic_slab_count += n;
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

/* the dead cell o of class c marked in its page's bitmap */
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

/* a cell for class c, whose list is empty; the rest of what was found goes on the list */
static FIC_NOINLINE void *fic_pool_refill(size_t c) {
  void *h = fic_pool_take(c);
  if (h == NULL) h = fic_pool_fresh(c);
  fic_free_list[c] = *(void **)h;
  FIC_UNPOISON(h, c * 8);
  return h;
}

static void fic_pool_release(void) {            /* give every slab back (all objects must be dead) */
  while (fic_pool_blocks != NULL) { fic_slab *s = fic_pool_blocks; fic_pool_blocks = s->next; free(s->block); }
  memset(fic_free_list, 0, sizeof fic_free_list);
  memset(fic_pool_queue, 0, sizeof fic_pool_queue);
  memset(fic_pool_bump, 0, sizeof fic_pool_bump);
  memset(fic_pool_bump_end, 0, sizeof fic_pool_bump_end);
  fic_pool_pages = fic_pool_pages_end = NULL; fic_slab_count = 0;
}

/* fic_free_obj that marks the cell */
static inline FIC_ALWAYS_INLINE void fic_free_bulk_obj(fic_ref o) {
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

/* fic_free_large goes on here with the object it is at and the bottom of its part of the drop stack: the
   releases of its general case in the same order */
static FIC_NOINLINE void fic_free_bulk(fic_ref o, size_t base) {
  for (;;) {
    fic_ref next = NULL;
    if (o->tag < 0xFFC0u && o->nptr - 1u <= 1u) {          /* a plain cell with one or two references, as in fic_free_slow */
      FIC_BULK_CHILD(((fic_ref *)(void *)(o + 1))[0]);
      if (o->nptr == 2) FIC_BULK_CHILD(((fic_ref *)(void *)(o + 1))[1]);
    } else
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

/* AL-1b (docs/notes/AL-1b.md): fic_walk_hist, the history of whether large drop walks free their cells in address order. The
 * bitmaps gain nothing for a program whose walks do (the class lists give the cells back in order already), so it need not pay for them,
 * nor for the count of the objects of each walk:
 *    0       nothing known, or not (yet) in order: every walk is counted, a large one marks its cells;
 *   > 0      in order: so many walks more, of any size, take the plain path: no count, no marks;
 *   < 0      so many walks more are counted; a large one among them is judged again, and if there is none the next FIC_WALK_PLAIN are plain.
 * A walk is judged when it has freed FIC_BULK_N objects, and takes the path of the verdict from there on. AL-1c: after a verdict "not in
 * order" it takes FIC_WALK_RUN verdicts "in order" in a row (fic_walk_run counts them) for plain walks; before the first such verdict, one.
 * So a program with a few ordered walks among many that are not, such as the compiler, keeps its marks (docs/notes/AL-1c.md).
 * -DFIC_WALK_PLAIN=0: no history, every large walk marks (AL-1, AL-2). */
#ifndef FIC_WALK_PLAIN
#  define FIC_WALK_PLAIN  16
#endif
#ifndef FIC_WALK_SAMPLE
#  define FIC_WALK_SAMPLE 2
#endif
#ifndef FIC_WALK_RUN
#  define FIC_WALK_RUN    16                    /* at least 1; 1 is AL-1b. The compiler has up to 10 in a row, AL-1c.md */
#endif
#ifndef FIC_WALK_LOOK
#  define FIC_WALK_LOOK   256u                  /* the cells looked at; more than a refill (FIC_REFILL) leaves on a list in address order */
#endif

/* the history is not 0: whether this walk is plain, and a step on */
static inline int fic_walk_turn(void) {
  int h = fic_walk_hist;
  if (h > 0) { fic_walk_hist = h > 1 ? h - 1 : -FIC_WALK_SAMPLE; return 1; }
  fic_walk_hist = h < -1 ? h + 1 : FIC_WALK_PLAIN;
  return 0;
}

/* whether the walk freed its cells in address order, up or down: its last FIC_WALK_LOOK cells of the class of o are the head of the
   class list, and 15 of 16 must lie next to the one before, or next but one */
static int fic_walk_ordered(fic_ref o) {
  unsigned c = o->cls, i, far = 0;
  uintptr_t near2 = (uintptr_t)c * 16;
  void *p, *q;
  if (c - 2u > FIC_MAX_CLASS - 2u || (p = fic_free_list[c]) == NULL) return 0;
  for (i = 1; i < FIC_WALK_LOOK; i++, p = q) {
    q = *(void **)p;
    if (q == NULL) return 0;
    if ((uintptr_t)p - (uintptr_t)q + near2 > 2 * near2 && ++far > FIC_WALK_LOOK / 16) return 0;
  }
  return 1;
}

static int fic_walk_run = FIC_WALK_RUN - 1;   /* large walks judged in order since the last one that was not; up to FIC_WALK_RUN */

/* a counted walk goes on here after FIC_BULK_N objects, with the object it is at */
static FIC_NOINLINE void fic_free_large(fic_ref o, size_t base) {
  if (FIC_WALK_PLAIN > 0 && fic_walk_ordered(o)) {
    if (fic_walk_run < FIC_WALK_RUN) fic_walk_run++;
    if (fic_walk_run >= FIC_WALK_RUN) { fic_walk_hist = FIC_WALK_PLAIN; fic_free_plain(o, base); return; }
  } else fic_walk_run = 0;
  fic_walk_hist = 0; fic_free_bulk(o, base);
}
#endif
