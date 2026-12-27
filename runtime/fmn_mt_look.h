/* fmn_mt_look.h -- AL-3, MT runtime. Not a header of its own: fmn_rt.h includes it after fmn_mt_hist.h when FMN_MT is defined.
 * The same rule as at the end of fmn_pool.h, for each thread and its own slabs. */
#ifdef FMN_BITMAP_POOL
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
static FMN_TLS int fmn_walk_rounds;                 /* the rounds of plain and counted walks since the last look */
#ifdef FMN_BULK_STATS
static FMN_TLS size_t fmn_n_look, fmn_n_swept;      /* looks at the class lists; lists that went into the bitmaps */
#endif

/* whether the list of class c has at least FMN_LOOK_CELLS cells and its head is not in address order */
static int fmn_list_scattered(unsigned c) {
  void *p = fmn_free_list[c];
  int i;
  if (fmn_list_order(c) != 2) return 0;
  for (i = 1; i < FMN_LOOK_CELLS; i++) if ((p = *(void **)p) == NULL) return 0;
  return 1;
}

/* a look: whether a list was moved. Only cells of this thread's slabs may be marked (AL-2); the others, which an ended thread left, stay on the
   list, and after FMN_WALK_LOOK of them the rest of it does too, so that a long list of them is not walked at every look */
static int fmn_pool_look(void) {
  const fmn_heap *self = fmn_heap_self;
  unsigned c;
  int found = 0;
  if (fmn_slab_count < FMN_LOOK_SLABS) return 0;
  FMN_BULK_STAT(fmn_n_look++);
  for (c = 2; c <= FMN_MAX_CLASS; c++) if (fmn_list_scattered(c)) {
    void *p = fmn_free_list[c], *q, **kept = &fmn_free_list[c];
    unsigned foreign = 0;
    FMN_BULK_STAT(fmn_n_swept++);
    for (; p != NULL && foreign < FMN_WALK_LOOK; p = q) {
      q = *(void **)p;
      if (FMN_SLAB_OF(p)->owner == self) fmn_pool_mark(p, (unsigned)c);
      else { *kept = p; kept = (void **)p; foreign++; }
    }
    *kept = p; found = 1;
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
