/* fmn_mt_await.h -- MT-F1 (docs/notes/MT-F1.md): await in an MT program, without the help of the thread of the awaited process. Not a header
 * of its own: fmn_conc.h includes it after fmn_mt_conc.h when FMN_MT is defined.
 *
 * A worker reads its inbox only between turns, and one step can be a long piece of work, so an await that had to be answered by the
 * home of the process waited for whatever that worker did next. Now a record's waiter list is atomic and any thread uses it:
 *   - an await pushes its node with compare and swap (newest first);
 *   - the end of the process (its own thread, fmn_conc_end) writes the exit value, stores the state, then exchanges the list for
 *     FMN_MT_CLOSED and wakes the waiters that it got, in the order in which they awaited. The list is closed for ever;
 *   - an await that finds FMN_MT_CLOSED knows that the process has ended, and may read the exit value (the acquire of the list sees
 *     the release of the exchange). So every waiter is woken exactly once: by the end, or by itself.
 * A node is only pushed, and the list only taken whole, so no node is read after another thread freed it.
 *
 * The order rule. What a process sent to a waiter before it ended must be in the waiter's mailbox when its await returns. A message of
 * another thread is posted to the waiter's thread before the process ends, and may still be in that inbox when the waiter sees the end.
 * So the exit value is not returned at once: the waiter posts its own wake to its own thread and blocks. The inbox is first in, first
 * out, so the message is delivered first. A process of the running thread has nothing on its way: its await returns at once. */
typedef struct fmn_mt_waiter { struct fmn_mt_waiter *next; fmn_ref p; uint32_t from; } fmn_mt_waiter;
static fmn_mt_waiter fmn_mt_waiters_closed;                        /* only its address is used */
#define FMN_MT_CLOSED (&fmn_mt_waiters_closed)

/* p (its count passes on), of thread `to`, goes on with the exit value of c, which has ended: posted behind what is in that inbox */
static void fmn_mt_wake_post(fmn_cproc *c, fmn_ref p, uint32_t to) {
  fmn_mt_item *it = fmn_mt_item_new(FMN_MI_WAKE);
  FMN_RC_DUP(c->exitv); it->w = fmn_w_p(c->exitv); it->isref = 1; it->p = p;
  fmn_mt_post_to(to, it);
}

/* p, a process of the running thread, on the list of c: 1 (its count is the node's); 0 when c has ended */
static int fmn_mt_waiter_push(fmn_cproc *c, fmn_ref p) {
  fmn_mt_waiter *n, *top = __atomic_load_n(&c->waiters, __ATOMIC_ACQUIRE);
  if (top == FMN_MT_CLOSED) return 0;
  n = (fmn_mt_waiter *)malloc(sizeof *n);
  if (n == NULL) fmn_oom();
  n->p = p; n->from = fmn_mt_self;
  do {
    if (top == FMN_MT_CLOSED) { free(n); return 0; }
    n->next = top;
  } while (!__atomic_compare_exchange_n(&c->waiters, &top, n, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE));
  return 1;
}

/* await c by the running process (R5); the caller holds a count of c */
static fmn_word fmn_mt_await(fmn_cproc *c) {
  fmn_ref p;
  if (FMN_MT_HOME(c) == fmn_mt_self && c->state != FMN_CONC_RUNNING) { FMN_RC_DUP(c->exitv); return fmn_w_p(fmn_task_succeed(fmn_w_p(c->exitv), 1)); }
  p = fmn_conc_cur();
  FMN_RC_DUP(p);
  if (!fmn_mt_waiter_push(c, p)) fmn_mt_wake_post(c, p, fmn_mt_self);   /* the order rule */
  return fmn_w_p(fmn_conc_block(&c->h, FMN_CONC_WAIT_AWAIT));
}

/* the end of c (its thread; the exit value and the state are written, the caller holds a count of c): the list is closed and its waiters
   woken, the first to await first, each by its own thread. At the teardown (fmn_conc_ending, one thread left) they are only let go */
static void fmn_mt_waiters_close(fmn_cproc *c) {
  fmn_mt_waiter *n = __atomic_exchange_n(&c->waiters, FMN_MT_CLOSED, __ATOMIC_ACQ_REL), *first = NULL;
  while (n != NULL) { fmn_mt_waiter *next = n->next; n->next = first; first = n; n = next; }
  while (first != NULL) {
    n = first; first = n->next;
    if (fmn_conc_ending) FMN_RC_DROP(n->p);
    else if (n->from == fmn_mt_self) {
      FMN_MT_DOM_PUSH_OF(n->p);
      FMN_RC_DUP(c->exitv); fmn_conc_wake(n->p, fmn_w_p(c->exitv), 1);
      FMN_RC_DROP(n->p);
      FMN_MT_DOM_POP();
    } else fmn_mt_wake_post(c, n->p, n->from);
    free(n);
  }
  fmn_mt_sh_ended();                                               /* MT-F2: one living process less on this worker */
}
