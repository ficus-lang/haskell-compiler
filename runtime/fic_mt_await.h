/* fic_mt_await.h -- MT-F1 (docs/notes/MT-F1.md): await in an MT program, without the help of the thread of the awaited process. Not a header
 * of its own: fic_conc.h includes it after fic_mt_conc.h when FIC_MT is defined.
 *
 * A worker reads its inbox only between turns, and one step can be a long piece of work, so an await that had to be answered by the
 * home of the process waited for whatever that worker did next. Now a record's waiter list is atomic and any thread uses it:
 *   - an await pushes its node with compare and swap (newest first);
 *   - the end of the process (its own thread, fic_conc_end) writes the exit value, stores the state, then exchanges the list for
 *     FIC_MT_CLOSED and wakes the waiters that it got, in the order in which they awaited. The list is closed for ever;
 *   - an await that finds FIC_MT_CLOSED knows that the process has ended, and may read the exit value (the acquire of the list sees
 *     the release of the exchange). So every waiter is woken exactly once: by the end, or by itself.
 * A node is only pushed, and the list only taken whole, so no node is read after another thread freed it.
 *
 * The order rule. What a process sent to a waiter before it ended must be in the waiter's mailbox when its await returns. A message of
 * another thread is posted to the waiter's thread before the process ends, and may still be in that inbox when the waiter sees the end.
 * So the exit value is not returned at once: the waiter posts its own wake to its own thread and blocks. The inbox is first in, first
 * out, so the message is delivered first. A process of the running thread has nothing on its way: its await returns at once. */
typedef struct fic_mt_waiter { struct fic_mt_waiter *next; fic_ref p; uint32_t from; } fic_mt_waiter;
static fic_mt_waiter fic_mt_waiters_closed;                        /* only its address is used */
#define FIC_MT_CLOSED (&fic_mt_waiters_closed)

/* p (its count passes on), of thread `to`, goes on with the exit value of c, which has ended: posted behind what is in that inbox */
static void fic_mt_wake_post(fic_cproc *c, fic_ref p, uint32_t to) {
  fic_mt_item *it = fic_mt_item_new(FIC_MI_WAKE);
  FIC_RC_DUP(c->exitv); it->w = fic_w_p(c->exitv); it->isref = 1; it->p = p;
  fic_mt_post_to(to, it);
}

/* p, a process of the running thread, on the list of c: 1 (its count is the node's); 0 when c has ended */
static int fic_mt_waiter_push(fic_cproc *c, fic_ref p) {
  fic_mt_waiter *n, *top = __atomic_load_n(&c->waiters, __ATOMIC_ACQUIRE);
  if (top == FIC_MT_CLOSED) return 0;
  n = (fic_mt_waiter *)malloc(sizeof *n);
  if (n == NULL) abort();
  n->p = p; n->from = fic_mt_self;
  do {
    if (top == FIC_MT_CLOSED) { free(n); return 0; }
    n->next = top;
  } while (!__atomic_compare_exchange_n(&c->waiters, &top, n, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE));
  return 1;
}

/* await c by the running process (R5); the caller holds a count of c */
static fic_word fic_mt_await(fic_cproc *c) {
  fic_ref p;
  if (FIC_MT_HOME(c) == fic_mt_self && c->state != FIC_CONC_RUNNING) { FIC_RC_DUP(c->exitv); return fic_w_p(fic_task_succeed(fic_w_p(c->exitv), 1)); }
  p = fic_conc_cur();
  FIC_RC_DUP(p);
  if (!fic_mt_waiter_push(c, p)) fic_mt_wake_post(c, p, fic_mt_self);   /* the order rule */
  return fic_w_p(fic_conc_block(&c->h, FIC_CONC_WAIT_AWAIT));
}

/* the end of c (its thread; the exit value and the state are written, the caller holds a count of c): the list is closed and its waiters
   woken, the first to await first, each by its own thread. At the teardown (fic_conc_ending, one thread left) they are only let go */
static void fic_mt_waiters_close(fic_cproc *c) {
  fic_mt_waiter *n = __atomic_exchange_n(&c->waiters, FIC_MT_CLOSED, __ATOMIC_ACQ_REL), *first = NULL;
  while (n != NULL) { fic_mt_waiter *next = n->next; n->next = first; first = n; n = next; }
  while (first != NULL) {
    n = first; first = n->next;
    if (fic_conc_ending) FIC_RC_DROP(n->p);
    else if (n->from == fic_mt_self) {
      FIC_MT_DOM_PUSH_OF(n->p);
      FIC_RC_DUP(c->exitv); fic_conc_wake(n->p, fic_w_p(c->exitv), 1);
      FIC_RC_DROP(n->p);
      FIC_MT_DOM_POP();
    } else fic_mt_wake_post(c, n->p, n->from);
    free(n);
  }
  fic_mt_sh_ended();                                               /* MT-F2: one living process less on this worker */
}
