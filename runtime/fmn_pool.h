/* fmn_pool.h -- AL-1 (docs/notes/AL-1.md): the pool of a single threaded program, with free cells marked in page bitmaps after a large
 * drop, so that they come back in address order. Embedded after fmn_rt.h, whose inline paths are those of the plain pool: an allocation
 * pops fmn_free_list[c], a free pushes. What differs from the plain pool:
 *   - a slab is 1 MB, 1 MB aligned, of sixteen 64 KB pages of one size class each. The slab starts with
 *     its pages' headers and a bitmap of one bit per 8 bytes, for the cells that are marked free. (With a header in every page the hole
 *     of 1 KB in 64 KB of cells doubles the L2 misses of a walk over a large tree: docs/notes/AL-1.md, bintree 15% slower);
 *   - a drop walk (fmn_free_slow) that has freed FMN_BULK_N objects goes on in fmn_free_bulk, which marks cells in their page's bitmap
 *     instead of pushing them. A page with a marked cell is on the queue of its class;
 *   - an empty class list is refilled (fmn_pool_refill, out of line) with up to FMN_REFILL cells in address order: from a queued page,
 *     else fresh ones of the class's current page. A cell is on a class list, or marked, or in use, or not carved yet.
 * -DFMN_NO_BITMAP_POOL gives the plain pool of fmn_rt.h, which web page builds (FMN_PAGE, FMN_SMALL) always use; an MT program has the
 * pool of fmn_mt_pool.h. */
#if defined(FMN_BITMAP_POOL) && !defined(FMN_MT)
#define FMN_REFILL   64u
#define FMN_PG_BYTES ((size_t)1 << 16)
#define FMN_PG_WORDS 128u                       /* of the bitmap: 64 KB / 8 bytes / 64 bits */
#define FMN_PG_NONE  0xFFFFFFFFu
#define FMN_SLAB_PGS (FMN_SLAB_BYTES / FMN_PG_BYTES)
typedef struct fmn_pg {
  struct fmn_pg *next;                          /* the queue of the class */
  uint32_t cls, low;                            /* low: the page has no bit before this word of the slab's bitmap; FMN_PG_NONE: no bit at all, and it is not on the queue */
} fmn_pg;
typedef struct fmn_slab {                       /* the start of a slab, in its first page */
  fmn_pg pg[FMN_SLAB_PGS];
  struct fmn_slab *next;                        /* in the first slab of a malloc'd block: the chain of the blocks, */
  void *block;                                  /* and the block */
  uint64_t bits[FMN_SLAB_PGS * FMN_PG_WORDS];
} fmn_slab;
#define FMN_SLAB_HEAD ((sizeof(fmn_slab) + 63) & ~(size_t)63)
#define FMN_SLAB_OF(o) ((fmn_slab *)((uintptr_t)(o) & ~(uintptr_t)(FMN_SLAB_BYTES - 1)))
#define FMN_SLAB_OFF(o) ((uint32_t)((uintptr_t)(o) & (FMN_SLAB_BYTES - 1)))
static fmn_slab *fmn_pool_blocks;
static fmn_pg *fmn_pool_queue[FMN_MAX_CLASS + 1];
static unsigned char *fmn_pool_bump[FMN_MAX_CLASS + 1], *fmn_pool_bump_end[FMN_MAX_CLASS + 1];     /* the class's current page */
static unsigned char *fmn_pool_pages, *fmn_pool_pages_end;           /* the pages of the newest block that have no class yet */
#ifdef FMN_BULK_STATS
static size_t fmn_n_bulk, fmn_n_refill_bits, fmn_n_refill_fresh;     /* cells marked; cells given out again, and for the first time */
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

/* a new block of slabs: a quarter of what there is, 1 to 16 slabs, and up to one slab for the alignment, which is never touched (so
   that a wasm32 program does not lose half of its address space to it) */
static void fmn_pool_block(void) {
  size_t n = fmn_slab_count / 4;
  fmn_slab *s;
  void *block;
  if (n < 1) n = 1;
  if (n > 16) n = 16;
  block = malloc((n + 1) * FMN_SLAB_BYTES);
  if (block == NULL && n > 1) { n = 1; block = malloc(2 * FMN_SLAB_BYTES); }
  if (block == NULL) fmn_oom();
  s = (fmn_slab *)(((uintptr_t)block + FMN_SLAB_BYTES - 1) & ~(uintptr_t)(FMN_SLAB_BYTES - 1));
  s->next = fmn_pool_blocks; s->block = block; fmn_pool_blocks = s;
  fmn_pool_pages = (unsigned char *)s; fmn_pool_pages_end = fmn_pool_pages + n * FMN_SLAB_BYTES;
  fmn_slab_count += n;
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

/* the dead cell o of class c marked in its page's bitmap */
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

/* a cell for class c, whose list is empty; the rest of what was found goes on the list */
static FMN_NOINLINE void *fmn_pool_refill(size_t c) {
  void *h = fmn_pool_take(c);
  if (h == NULL) h = fmn_pool_fresh(c);
  fmn_free_list[c] = *(void **)h;
  FMN_UNPOISON(h, c * 8);
  return h;
}

static void fmn_pool_release(void) {            /* give every slab back (all objects must be dead) */
  while (fmn_pool_blocks != NULL) { fmn_slab *s = fmn_pool_blocks; fmn_pool_blocks = s->next; free(s->block); }
  memset(fmn_free_list, 0, sizeof fmn_free_list);
  memset(fmn_pool_queue, 0, sizeof fmn_pool_queue);
  memset(fmn_pool_bump, 0, sizeof fmn_pool_bump);
  memset(fmn_pool_bump_end, 0, sizeof fmn_pool_bump_end);
  fmn_pool_pages = fmn_pool_pages_end = NULL; fmn_slab_count = 0;
}

/* fmn_free_obj that marks the cell */
static inline FMN_ALWAYS_INLINE void fmn_free_bulk_obj(fmn_ref o) {
  unsigned c = o->cls;
#ifdef FMN_COUNTING
  fmn_live_objects--;
#endif
#ifdef FMN_DROP_ALL
  fmn_reg_del(o);
#endif
  if (c - 2u <= FMN_MAX_CLASS - 2u) { fmn_pool_mark(o, c); return; }
#ifdef FMN_HUGE
  if (c == FMN_HUGE_CLS) { fmn_huge_free(o); return; }
#endif
  free(o);
}

#define FMN_BULK_CHILD(kexpr) do { \
    fmn_ref k_ = (kexpr); \
    if (--k_->rc == 0) { \
      if (fmn_is_leaf(k_)) fmn_free_bulk_obj(k_); \
      else { if (next != NULL) fmn_dpush(next); next = k_; } \
    } \
  } while (0)

/* fmn_free_large goes on here with the object it is at and the bottom of its part of the drop stack: the
   releases of its general case in the same order */
static FMN_NOINLINE void fmn_free_bulk(fmn_ref o, size_t base) {
  for (;;) {
    fmn_ref next = NULL;
    if (o->tag < 0xFFC0u && o->nptr - 1u <= 1u) {          /* a plain cell with one or two references, as in fmn_free_slow */
      FMN_BULK_CHILD(((fmn_ref *)(void *)(o + 1))[0]);
      if (o->nptr == 2) FMN_BULK_CHILD(((fmn_ref *)(void *)(o + 1))[1]);
    } else
    switch (o->tag) {
    case FMN_TAG_VEC_REF: {
      fmn_vec *v = FMN_VEC(o);
      int64_t i;
      for (i = 0; i < v->len; i++) FMN_BULK_CHILD(*(fmn_ref *)(void *)(v->data + (size_t)i * v->esize));
      break; }
    case FMN_TAG_VEC_RAW:
      break;
    case FMN_TAG_STRING:
      if (o->nptr != 0) FMN_BULK_CHILD(FMN_STRVIEW(o)->parent);
      break;
    case FMN_TAG_VECTOR: {
      fmn_vector *v = FMN_VECTOR(o);
      const fmn_vdesc *d = v->desc;
      if (d != NULL) {
        unsigned char *e = v->data;
        int64_t i;
        uint32_t k;
        for (i = 0; i < v->len; i++, e += v->esize)
          for (k = 0; k < d->nref; k++) FMN_BULK_CHILD(*(fmn_ref *)(void *)(e + d->off[k]));
      }
      break; }
    case FMN_TAG_PAP: {
      fmn_pap *p = (fmn_pap *)o;
      uint32_t i;
      FMN_BULK_CHILD(p->fun);
      for (i = 0; i < p->nargs; i++) if ((p->mask >> i) & 1u) FMN_BULK_CHILD(p->args[i].p);
      break; }
    default: {
      char *kid = (char *)(o + 1);
      unsigned i, n = o->nptr;
      size_t stride = FMN_KID_STRIDE(o);
      if (o->tag == FMN_TAG_CLOSURE) kid += sizeof(void *);                              /* skip the code pointer */
      for (i = 0; i < n; i++) FMN_BULK_CHILD(*(fmn_ref *)(void *)(kid + i * stride));
      break; }
    }
    fmn_free_bulk_obj(o);
    if (next != NULL) { o = next; continue; }
    if (fmn_dtop > base) o = fmn_dstack[--fmn_dtop];
    else break;
  }
}

/* AL-1b (docs/notes/AL-1b.md): fmn_walk_hist, the history of whether large drop walks free their cells in address order. The
 * bitmaps gain nothing for a program whose walks do (the class lists give the cells back in order already), so it need not pay for them,
 * nor for the count of the objects of each walk:
 *    0       nothing known, or not (yet) in order: every walk is counted, a large one marks its cells;
 *   > 0      in order: so many walks more, of any size, take the plain path: no count, no marks;
 *   < 0      so many walks more are counted; a large one among them is judged again, and if there is none the next FMN_WALK_PLAIN are plain.
 * A walk is judged when it has freed FMN_BULK_N objects, and takes the path of the verdict from there on. AL-1c: after a verdict "not in
 * order" it takes FMN_WALK_RUN verdicts "in order" in a row (fmn_walk_run counts them) for plain walks; before the first such verdict, one.
 * So a program with a few ordered walks among many that are not, such as the compiler, keeps its marks (docs/notes/AL-1c.md).
 * -DFMN_WALK_PLAIN=0: no history, every large walk marks (AL-1, AL-2). */
#ifndef FMN_WALK_PLAIN
#  define FMN_WALK_PLAIN  16
#endif
#ifndef FMN_WALK_SAMPLE
#  define FMN_WALK_SAMPLE 2
#endif
#ifndef FMN_WALK_RUN
#  define FMN_WALK_RUN    16                    /* at least 1; 1 is AL-1b. The compiler has up to 10 in a row, AL-1c.md */
#endif
#ifndef FMN_WALK_LOOK
#  define FMN_WALK_LOOK   256u                  /* the cells looked at; more than a refill (FMN_REFILL) leaves on a list in address order */
#endif

/* the first FMN_WALK_LOOK cells of the list of class c: 1: in address order, up or down (15 of 16 lie next to the one before, or next but
   one), 2: not, 0: the list is shorter */
static int fmn_list_order(unsigned c) {
  unsigned i, far = 0;
  uintptr_t near2 = (uintptr_t)c * 16;
  void *p = fmn_free_list[c], *q;
  if (p == NULL) return 0;
  for (i = 1; i < FMN_WALK_LOOK; i++, p = q) {
    q = *(void **)p;
    if (q == NULL) return 0;
    if ((uintptr_t)p - (uintptr_t)q + near2 > 2 * near2) far++;
  }
  return far > FMN_WALK_LOOK / 16 ? 2 : 1;
}

/* whether the walk freed its cells in address order: the last ones of the class of o are the head of the class list */
static int fmn_walk_ordered(fmn_ref o) {
  unsigned c = o->cls;
  return c - 2u <= FMN_MAX_CLASS - 2u && fmn_list_order(c) == 1;
}

static int fmn_walk_run = FMN_WALK_RUN - 1;   /* large walks judged in order since the last one that was not; up to FMN_WALK_RUN */

/* a counted walk goes on here after FMN_BULK_N objects, with the object it is at */
static FMN_NOINLINE void fmn_free_large(fmn_ref o, size_t base) {
  if (FMN_WALK_PLAIN > 0 && fmn_walk_ordered(o)) {
    if (fmn_walk_run < FMN_WALK_RUN) fmn_walk_run++;
    if (fmn_walk_run >= FMN_WALK_RUN) { fmn_walk_hist = FMN_WALK_PLAIN; fmn_walk_left = 1; fmn_free_plain(o, base); return; }
  } else fmn_walk_run = 0;
  fmn_walk_hist = 0; fmn_free_bulk(o, base);
}

/* AL-3 (docs/notes/AL-3.md): the cells that SMALL walks and single frees leave on the class lists. No walk of such a program reaches FMN_BULK_N,
 * so nothing was ever marked, and the lists, handed out and refilled in another order each time, lost all order (nql: 5 repetitions took 14
 * times one). So every FMN_LOOK_WALKS walks the class lists are looked at, and one that is long and out of order goes into the
 * bitmaps as a whole: a cell is moved at most once for each time it was freed. fmn_walk_left counts down to the next look; while the
 * history is not 0 it is 1, so that fmn_free_slow has one test for both, and every walk comes to fmn_free_turn. */
#ifndef FMN_LOOK_WALKS
#  define FMN_LOOK_WALKS  131072                /* counted walks between two looks; 0: no looks (AL-1c) */
#endif
#ifndef FMN_LOOK_SLABS
#  define FMN_LOOK_SLABS  4                     /* a pool of fewer slabs is not looked at: its free cells are in the cache in any order */
#endif
#ifndef FMN_LOOK_CELLS
#  define FMN_LOOK_CELLS  4096                  /* a shorter class list stays as it is */
#endif
static int fmn_walk_rounds;                 /* the rounds of plain and counted walks since the last look */
#ifdef FMN_BULK_STATS
static size_t fmn_n_look, fmn_n_swept;      /* looks at the class lists; lists that went into the bitmaps */
#endif

/* whether the list of class c has at least FMN_LOOK_CELLS cells and its head is not in address order */
static int fmn_list_scattered(unsigned c) {
  void *p = fmn_free_list[c];
  int i;
  if (fmn_list_order(c) != 2) return 0;
  for (i = 1; i < FMN_LOOK_CELLS; i++) if ((p = *(void **)p) == NULL) return 0;
  return 1;
}

/* a look: whether a list was moved */
static int fmn_pool_look(void) {
  unsigned c;
  int found = 0;
  if (fmn_slab_count < FMN_LOOK_SLABS) return 0;
  FMN_BULK_STAT(fmn_n_look++);
  for (c = 2; c <= FMN_MAX_CLASS; c++) if (fmn_list_scattered(c)) {
    void *p = fmn_free_list[c], *q;
    FMN_BULK_STAT(fmn_n_swept++);
    for (; p != NULL; p = q) { q = *(void **)p; fmn_pool_mark(p, (unsigned)c); }
    fmn_free_list[c] = NULL; found = 1;
  }
  return found;
}

/* a walk for which fmn_walk_left has come to 0: a turn of the history, or a look. A list moved while the history is not 0 ends the plain
   walks, as a large walk out of order does */
static FMN_NOINLINE void fmn_free_turn(fmn_ref o) {
  int h = fmn_walk_hist;
  if (h == 0) {
    fmn_walk_left = FMN_LOOK_WALKS > 0 ? FMN_LOOK_WALKS : INT32_MAX;
    if (FMN_LOOK_WALKS > 0) fmn_pool_look();
  } else {
    fmn_walk_left = 1;
    if (h > 0) { fmn_walk_hist = h > 1 ? h - 1 : -FMN_WALK_SAMPLE; fmn_free_plain(o, fmn_dtop); return; }
    fmn_walk_hist = h < -1 ? h + 1 : FMN_WALK_PLAIN;
    if (FMN_LOOK_WALKS > 0 && h == -1 && ++fmn_walk_rounds > FMN_LOOK_WALKS / (FMN_WALK_PLAIN + FMN_WALK_SAMPLE)) {
      fmn_walk_rounds = 0;
      if (fmn_pool_look()) fmn_walk_hist = fmn_walk_run = 0;
    }
  }
  fmn_free_counted(o);
}
#endif
