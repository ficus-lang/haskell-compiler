/* fic_mt_conc.h -- T1c-2 (docs/T1C-REFRESH.md section 3, "Transfer at a crossing"; T1-D8): the crossings of Concurrent in an MT program.
 * Not a header of its own: fic_conc.h includes it (before fic_conc_end) when FIC_MT is defined; fic_mt_spawn.h is its spawn.
 *
 * A value leaves its domain at four places of T1a, and each runs the crossing walk of fic_mt_cross.h:
 *   - send: the message, for the receiving process's domain (a channel: for the app's, 0, where its manager runs);
 *   - spawn, spawnWith: the body (the closure that holds the arguments), for the new domain; the value `Killed`, kept in the record;
 *   - the end of a process: its exit value, kept in the record, which every `await` (from any domain) reads: marked shared;
 *   - await: the exit value, shared already (above).
 * The operation closures of fic_conc.h hold a count of what they carry, because a task may be run more than once. When the closure has
 * one holder at its entry (the frame the scheduler pops right after the call), it cannot run again: its count of the message (or of
 * the body) passes to the receiver, so a value of count 1 is MOVED (stays local; a 64 MB unique Vector arrives with count 1). Otherwise
 * the walk sees a count above 1 and marks the value shared. --no-rc programs keep no counts: nothing is walked.
 * The records of fic_conc.h (process and channel) are shared from their birth: every domain that names a Pid or a Channel counts it.
 * Deliveries (the mail appended to the receiver's mailbox, its wake, the waiters' wakes at an end, the stop of a killed process) are the
 * receiver's work: they run "as" the receiver (FIC_MT_DOM_PUSH; the owner check of FIC_CHECK, fic_mt_owner.h). With FIC_WORKERS=0
 * (T1c-2) every domain runs on the loop thread; T1c-3 posts these to the receiver's worker. */

/* the crossings of the program (FIC_STATS: printed at fic_conc_teardown): walks, nodes moved, nodes marked shared */
static size_t fic_mt_conc_walks, fic_mt_conc_moved, fic_mt_conc_marked;
static void fic_mt_conc_count(void) { fic_mt_conc_walks++; fic_mt_conc_moved += fic_x_moved; fic_mt_conc_marked += fic_x_marked; }
static FIC_UNUSED void fic_mt_conc_stats(void) {
#if defined(FIC_STATS)
  fprintf(stderr, "FIC_STATS crossings: walks %zu moved %zu marked %zu\n", fic_mt_conc_walks, fic_mt_conc_moved, fic_mt_conc_marked);
#endif
}

/* the reference in *slot of the operation closure op, for the receiver: taken out (the closure's count passes on) when op has one holder,
   else a count of its own */
static fic_ref fic_mt_conc_take(fic_ref op, fic_ref *slot) {
  fic_ref v = *slot;
#ifdef FIC_RC
  if (FIC_RC_READ(op) == 1) { *slot = fic_none(); return v; }
  FIC_RC_DUP(v);
#else
  (void)op;
#endif
  return v;
}
/* send: the message of the operation (o->w, counted in o->r) for the domain `to`: its count taken out of the closure or added, then the
   walk. o->w keeps the pointer for the mail (the closure's walks release r only) */
static void fic_mt_conc_msg(fic_conc_op *o, uint32_t to) {
  fic_ref m = fic_mt_conc_take(&o->h, &o->r);
#ifdef FIC_RC
  fic_cross_to(m, to); fic_mt_conc_count();
#else
  (void)m; (void)to;
#endif
}
/* a value that the record keeps for every domain (an exit value, Killed): shared */
static fic_ref fic_mt_conc_shared(fic_ref v) {
#ifdef FIC_RC
  fic_mt_share(v); fic_mt_conc_count();
#endif
  return v;
}
/* a new record (process or channel): shared from its birth (T1c-1 review S3: never walked below; the registry reclaims it) */
static void fic_mt_conc_born(fic_ref r) {
  r->rc |= FIC_SHARED;
  FIC_MT_CROSSED(r);
}
/* the end of c: its waiters woken in order, each in its own domain (the list's cells and the waiters are theirs) */
static void fic_mt_conc_wake_awaiters(fic_cproc *c) {
  fic_ref l = c->awaiters;
  c->awaiters = fic_none();
  while (l != FIC_NONE) {
    fic_sched_cell *cell = (fic_sched_cell *)l;
    fic_ref next = cell->tail, w = cell->head;
    FIC_MT_DOM_PUSH_OF(l);
#ifdef FIC_RC
    if (FIC_RC_READ(l) == 1) { cell->tail = fic_none(); cell->head = fic_none(); }   /* the cell's counts pass to next and w */
    else { FIC_RC_DUP(next); FIC_RC_DUP(w); }
    FIC_RC_DROP(l);
#endif
    if (!fic_conc_ending) { FIC_RC_DUP(c->exitv); fic_conc_wake(w, fic_w_p(c->exitv), 1); }
    FIC_RC_DROP(w);
    FIC_MT_DOM_POP();
    l = next;
  }
}
