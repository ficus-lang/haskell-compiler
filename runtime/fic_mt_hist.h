/* fic_mt_hist.h -- AL-1b, MT runtime. Not a header of its own: fic_rt.h includes it after fic_mt_bulk.h when FIC_MT is defined.
 * The same rule and the same text as at the end of fic_pool.h, for each thread. */
#ifdef FIC_BITMAP_POOL
/* AL-1b (docs/notes/AL-1b.md): fic_walk_hist, each thread's history of whether large drop walks free their cells in address order. The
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
  unsigned c = o->cls & ~FIC_CLS_CROSSED, i, far = 0;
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

static FIC_TLS int fic_walk_run = FIC_WALK_RUN - 1;   /* large walks judged in order since the last one that was not; up to FIC_WALK_RUN */

/* a counted walk goes on here after FIC_BULK_N objects, with the object it is at */
static FIC_NOINLINE void fic_free_large(fic_ref o, size_t base) {
  if (FIC_WALK_PLAIN > 0 && fic_walk_ordered(o)) {
    if (fic_walk_run < FIC_WALK_RUN) fic_walk_run++;
    if (fic_walk_run >= FIC_WALK_RUN) { fic_walk_hist = FIC_WALK_PLAIN; fic_free_plain(o, base); return; }
  } else fic_walk_run = 0;
  fic_walk_hist = 0; fic_free_bulk(o, base);
}
#endif
