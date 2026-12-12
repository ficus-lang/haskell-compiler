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
 * (T1c-2) every domain runs on the loop thread; T1c-3 posts these to the receiver's thread (fic_mt_work.h, fic_mt_deliver.h). */

/* the crossings of the program (FIC_STATS: printed at fic_conc_teardown): walks, nodes moved, nodes marked shared */
static size_t fic_mt_conc_walks, fic_mt_conc_moved, fic_mt_conc_marked;   /* T1c-3: atomic (any thread walks) */
static void fic_mt_conc_count(void) {
  __atomic_add_fetch(&fic_mt_conc_walks, 1, __ATOMIC_RELAXED);
  __atomic_add_fetch(&fic_mt_conc_moved, fic_x_moved, __ATOMIC_RELAXED); __atomic_add_fetch(&fic_mt_conc_marked, fic_x_marked, __ATOMIC_RELAXED);
}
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
/* T1c-3: a process that awaits c (p: its count, from: its thread), last in the list (c's thread) */
static void fic_mt_waiter_add(fic_cproc *c, fic_ref p, uint32_t from) {
  fic_mt_waiter *n = (fic_mt_waiter *)malloc(sizeof *n), **at = &c->waiters;
  if (n == NULL) abort();
  n->next = NULL; n->p = p; n->from = from;
  while (*at != NULL) at = &(*at)->next;
  *at = n;
}
/* the end of c (c's thread): its waiters woken in order, each by its own thread (T1c-3: posted when that is another one; T1c-2: in its
   own domain). At the teardown (fic_conc_ending, one thread left) they are only let go */
static void fic_mt_conc_wake_awaiters(fic_cproc *c) {
  fic_mt_waiter *n = c->waiters;
  c->waiters = NULL;
  while (n != NULL) {
    fic_mt_waiter *next = n->next;
    if (fic_conc_ending) FIC_RC_DROP(n->p);
    else if (n->from == fic_mt_self) {
      FIC_MT_DOM_PUSH_OF(n->p);
      FIC_RC_DUP(c->exitv); fic_conc_wake(n->p, fic_w_p(c->exitv), 1);
      FIC_RC_DROP(n->p);
      FIC_MT_DOM_POP();
    } else {
      fic_mt_item *it = fic_mt_item_new(FIC_MI_WAKE);
      FIC_RC_DUP(c->exitv); it->w = fic_w_p(c->exitv); it->isref = 1; it->p = n->p;
      fic_mt_post_to(n->from, it);
    }
    free(n);
    n = next;
  }
}
