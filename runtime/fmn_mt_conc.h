/* fmn_mt_conc.h -- T1c-2 (docs/T1C-REFRESH.md section 3, "Transfer at a crossing"; T1-D8): the crossings of Concurrent in an MT program.
 * Not a header of its own: fmn_conc.h includes it (before fmn_conc_end) when FMN_MT is defined; fmn_mt_spawn.h is its spawn.
 *
 * A value leaves its domain at four places of T1a, and each runs the crossing walk of fmn_mt_cross.h:
 *   - send: the message, for the receiving process's domain (a channel: for the app's, 0, where its manager runs);
 *   - spawn, spawnWith: the body (the closure that holds the arguments), for the new domain; the value `Killed`, kept in the record;
 *   - the end of a process: its exit value, kept in the record, which every `await` (from any domain) reads: marked shared;
 *   - await: the exit value, shared already (above; fmn_mt_await.h).
 * The operation closures of fmn_conc.h hold a count of what they carry, because a task may be run more than once. When the closure has
 * one holder at its entry (the frame the scheduler pops right after the call), it cannot run again: its count of the message (or of
 * the body) passes to the receiver, so a value of count 1 is MOVED (stays local; a 64 MB unique Vector arrives with count 1). Otherwise
 * the walk sees a count above 1 and marks the value shared. --no-rc programs keep no counts: nothing is walked.
 * The records of fmn_conc.h (process and channel) are shared from their birth: every domain that names a Pid or a Channel counts it.
 * Deliveries (the mail appended to the receiver's mailbox, its wake, the waiters' wakes at an end, the stop of a killed process) are the
 * receiver's work: they run "as" the receiver (FMN_MT_DOM_PUSH; the owner check of FMN_CHECK, fmn_mt_owner.h). With FMN_WORKERS=0
 * (T1c-2) every domain runs on the loop thread; T1c-3 posts these to the receiver's thread (fmn_mt_work.h, fmn_mt_deliver.h). */

/* the crossings of the program (FMN_STATS: printed at fmn_conc_teardown): walks, nodes moved, nodes marked shared */
static size_t fmn_mt_conc_walks, fmn_mt_conc_moved, fmn_mt_conc_marked;   /* T1c-3: atomic (any thread walks) */
static void fmn_mt_conc_count(void) {
  __atomic_add_fetch(&fmn_mt_conc_walks, 1, __ATOMIC_RELAXED);
  __atomic_add_fetch(&fmn_mt_conc_moved, fmn_x_moved, __ATOMIC_RELAXED); __atomic_add_fetch(&fmn_mt_conc_marked, fmn_x_marked, __ATOMIC_RELAXED);
}
static FMN_UNUSED void fmn_mt_conc_stats(void) {
#if defined(FMN_STATS)
  fprintf(stderr, "FMN_STATS crossings: walks %zu moved %zu marked %zu\n", fmn_mt_conc_walks, fmn_mt_conc_moved, fmn_mt_conc_marked);
#endif
}

/* the reference in *slot of the operation closure op, for the receiver: taken out (the closure's count passes on) when op has one holder,
   else a count of its own */
static fmn_ref fmn_mt_conc_take(fmn_ref op, fmn_ref *slot) {
  fmn_ref v = *slot;
#ifdef FMN_RC
  if (FMN_RC_READ(op) == 1) { *slot = fmn_none(); return v; }
  FMN_RC_DUP(v);
#else
  (void)op;
#endif
  return v;
}
/* send: the message of the operation (o->w, counted in o->r) for the domain `to`: its count taken out of the closure or added, then the
   walk. o->w keeps the pointer for the mail (the closure's walks release r only) */
static void fmn_mt_conc_msg(fmn_conc_op *o, uint32_t to) {
  fmn_ref m = fmn_mt_conc_take(&o->h, &o->r);
#ifdef FMN_RC
  fmn_cross_to(m, to); fmn_mt_conc_count();
#else
  (void)m; (void)to;
#endif
}
/* a value that the record keeps for every domain (an exit value, Killed): shared */
static fmn_ref fmn_mt_conc_shared(fmn_ref v) {
#ifdef FMN_RC
  fmn_mt_share(v); fmn_mt_conc_count();
#endif
  return v;
}
/* a new record (process or channel): shared from its birth (T1c-1 review S3: never walked below; the registry reclaims it) */
static void fmn_mt_conc_born(fmn_ref r) {
  r->rc |= FMN_SHARED;
  FMN_MT_CROSSED(r);
}
