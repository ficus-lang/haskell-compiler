/* fic_mt_shared.h -- MT-F2 (docs/notes/MT-F2.md): the shared queue of the Concurrent processes that have not started. Not a header of its own:
 * fic_conc.h includes it after fic_mt_work.h when FIC_MT is defined.
 *
 * A spawn used to choose the worker at once, round robin, so a process could wait behind a worker busy with a long step while others had
 * nothing to do. Now the spawn's item goes to one queue, oldest first, and a worker with nothing to run takes the next one. The taker
 * becomes the home of the process, before its first step, and stays it. FIC_MT_PIN=1 in the environment gives the round robin back;
 * one worker alone has no choice and takes its spawns in its inbox as before, unless FIC_MT_PIN=0.
 *
 * Before the start. fic_cproc.home is FIC_MT_UNSTARTED and fic_cproc.unstarted is the item in the queue. A send or a kill cannot be posted
 * to a home yet: its item is kept with the spawn's (fic_mt_sh_pend: a circular list, the spawn item's `key` is its last one). The taker, under
 * the same mutex, sets the home and takes that list; it makes the process, then delivers the list, and only then looks at its inbox
 * again. So messages keep their order: what was sent before the home was known is delivered before anything posted to the home. A kill
 * before the start ends the process as Killed before its first step. An await needs no home (fic_mt_await.h).
 *
 * Who takes. A worker whose run queue is empty; one that always has something to run takes one after FIC_MT_BUDGET steps with a process
 * waiting, so nothing waits for ever. A started process never moves, so idle workers must not fill up by chance: servers that each block at
 * once would all start on the first worker that wakes. So a worker with more living processes (`live`) than some other worker leaves a
 * process to the others for FIC_MT_SH_GRACE_MS from when it first saw it. A worker without living processes never waits (a farm of pieces).
 *
 * Sleep and wake. A worker marks itself idle (`idle`, fic_mt_sh.idle), then looks at the length of the queue; a spawn makes the queue longer,
 * then looks for an idle worker (all sequentially consistent): one of them sees the other. fic_mt_sh_poke claims the mark and signals under the
 * worker's mutex, so the signal is not lost. One worker is woken at a time (`waking`): the woken one first counts itself off, then looks
 * at the queue, so it sees what was queued meanwhile. A worker that leaves the queue with something in it (it took one of several, or has its
 * own work) pokes the next. So a row of small processes does not wake every worker. One that may not take yet sleeps until the grace of the oldest ends. Lock order: a worker's mu, then
 * fic_mt_sh.mu; fic_mt_sh_poke takes a worker's mu and must be called without fic_mt_sh.mu.
 *
 * The end. A process in the queue counts in fic_mt_busy_n, as an item in an inbox does. What is queued when the workers stop is dropped by
 * the loop thread after the join (fic_mt_sh_drop); fic_conc_teardown then ends those records as it ends every running one. */
#ifndef FIC_MT_SH_GRACE_MS
#  define FIC_MT_SH_GRACE_MS 0.25
#endif
static struct {                                                    /* on cache lines of its own: every spawn and every take writes it */
  char before[64];
  pthread_mutex_t mu;
  fic_mt_item *head, *tail;                                        /* under the mutex: the spawn items */
  size_t n;                                                        /* atomic; written under the mutex: how many */
  char between[64];
  uint32_t idle, waking;                                           /* atomic: the workers that are FIC_MT_IDLE, FIC_MT_WOKEN */
  char after[64];
} fic_mt_sh = { { 0 }, PTHREAD_MUTEX_INITIALIZER, NULL, NULL, 0, { 0 }, 0, 0, { 0 } };
enum { FIC_MT_IDLE = 1, FIC_MT_WOKEN };                             /* fic_mt_worker.idle: waits; a poke has claimed it, it has not looked yet */
static int fic_mt_sh_on;                                           /* written once, before the workers start */

static void fic_mt_sh_init(long workers) {
  const char *s = getenv("FIC_MT_PIN");
  fic_mt_sh_on = s != NULL && *s != 0 ? strcmp(s, "0") == 0 : workers > 1;
}
static int fic_mt_sh_waits(void) { return __atomic_load_n(&fic_mt_sh.n, __ATOMIC_SEQ_CST) != 0; }

/* wake the idle worker with the fewest living processes, if there is an idle one */
static void fic_mt_sh_poke(void) {
  while (__atomic_load_n(&fic_mt_sh.waking, __ATOMIC_SEQ_CST) == 0 && __atomic_load_n(&fic_mt_sh.idle, __ATOMIC_SEQ_CST) != 0) {
    fic_mt_worker *w = NULL;
    uint32_t i, best = 0, want = FIC_MT_IDLE;
    for (i = 0; i < fic_mt_nw; i++) {
      fic_mt_worker *x = &fic_mt_ws[i];
      uint32_t live;
      if (__atomic_load_n(&x->idle, __ATOMIC_SEQ_CST) != FIC_MT_IDLE) continue;
      live = __atomic_load_n(&x->live, __ATOMIC_RELAXED);
      if (w == NULL || live < best) { w = x; best = live; }
    }
    if (w == NULL) return;                                         /* the marks went away: those workers look at the queue themselves */
    __atomic_add_fetch(&fic_mt_sh.waking, 1, __ATOMIC_SEQ_CST);    /* before the claim: w counts itself off */
    if (!__atomic_compare_exchange_n(&w->idle, &want, FIC_MT_WOKEN, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) { __atomic_sub_fetch(&fic_mt_sh.waking, 1, __ATOMIC_SEQ_CST); continue; }
    __atomic_sub_fetch(&fic_mt_sh.idle, 1, __ATOMIC_SEQ_CST);
    pthread_mutex_lock(&w->mu);
    if (w->waiting) pthread_cond_signal(&w->cv);
    pthread_mutex_unlock(&w->mu);
    return;
  }
}

/* a spawn: its item (c and the body, both counted) at the end of the queue */
static void fic_mt_sh_push(fic_cproc *c, fic_mt_item *it) {
  it->next = NULL; it->key = NULL; it->at = 0;
  c->unstarted = it;                                               /* nobody else knows c yet */
  __atomic_store_n(&c->home, FIC_MT_UNSTARTED, __ATOMIC_RELEASE);
  __atomic_add_fetch(&fic_mt_busy_n, 1, __ATOMIC_ACQ_REL);
  pthread_mutex_lock(&fic_mt_sh.mu);
  if (fic_mt_sh.tail != NULL) fic_mt_sh.tail->next = it; else fic_mt_sh.head = it;
  fic_mt_sh.tail = it;
  __atomic_add_fetch(&fic_mt_sh.n, 1, __ATOMIC_SEQ_CST);
  pthread_mutex_unlock(&fic_mt_sh.mu);
  fic_mt_sh_poke();
}

/* an item (send, kill) for the process c: kept with c when it has not started, else 0 */
static int fic_mt_sh_pend(fic_cproc *c, fic_mt_item *it) {
  fic_mt_item *s;
  pthread_mutex_lock(&fic_mt_sh.mu);
  s = c->unstarted;
  if (s != NULL) {
    fic_mt_item *last = (fic_mt_item *)s->key;
    if (last != NULL) { it->next = last->next; last->next = it; } else it->next = it;
    s->key = it;
  }
  pthread_mutex_unlock(&fic_mt_sh.mu);
  return s != NULL;
}
/* post an item to the thread of the process c, or keep it until c has one */
static void fic_mt_post_proc(fic_cproc *c, fic_mt_item *it) {
  if (FIC_MT_HOME(c) == FIC_MT_UNSTARTED && fic_mt_sh_pend(c, it)) return;
  fic_mt_post_to(FIC_MT_HOME(c), it);
}
/* the items kept with a spawn item, as a chain, oldest first (under the mutex, or after the join) */
static fic_mt_item *fic_mt_sh_kept(fic_mt_item *s) {
  fic_mt_item *last = (fic_mt_item *)s->key, *first = NULL;
  if (last != NULL) { first = last->next; last->next = NULL; }
  s->key = NULL;
  return first;
}

/* under the mutex, the queue not empty: 0 when w may take the oldest process now, else the time (fic_mt_mono_ms) from which it may */
static double fic_mt_sh_from(fic_mt_worker *w) {
  uint32_t i, live = __atomic_load_n(&w->live, __ATOMIC_RELAXED);
  double now;
  if (live == 0) return 0;
  for (i = 0; i < fic_mt_nw; i++) if (__atomic_load_n(&fic_mt_ws[i].live, __ATOMIC_RELAXED) < live) break;
  if (i == fic_mt_nw) return 0;
  now = fic_mt_mono_ms();
  if (fic_mt_sh.head->at == 0) fic_mt_sh.head->at = now;
  return now >= fic_mt_sh.head->at + FIC_MT_SH_GRACE_MS ? 0 : fic_mt_sh.head->at + FIC_MT_SH_GRACE_MS;
}

/* a worker with nothing to run, before it waits (it holds w->mu): the idle mark. -1: a process waits that it may take; a time: one that it
   may take from then on; 0: none waits */
static double fic_mt_sh_sleep(fic_mt_worker *w) {
  double from = 0;
  if (!fic_mt_sh_on) return 0;
  if (__atomic_load_n(&w->idle, __ATOMIC_RELAXED) != FIC_MT_IDLE) {
    int woken = __atomic_exchange_n(&w->idle, FIC_MT_IDLE, __ATOMIC_SEQ_CST) == FIC_MT_WOKEN;
    __atomic_add_fetch(&fic_mt_sh.idle, 1, __ATOMIC_SEQ_CST);
    if (woken) __atomic_sub_fetch(&fic_mt_sh.waking, 1, __ATOMIC_SEQ_CST);
  }
  if (__atomic_load_n(&fic_mt_sh.n, __ATOMIC_SEQ_CST) == 0) return 0;
  pthread_mutex_lock(&fic_mt_sh.mu);
  if (fic_mt_sh.head != NULL) { from = fic_mt_sh_from(w); if (from == 0) from = -1; }
  pthread_mutex_unlock(&fic_mt_sh.mu);
  return from;
}
/* it goes on: the mark is taken back and counted off; fic_mt_sh_run looks at the queue next */
static void fic_mt_sh_awake(fic_mt_worker *w) {
  if (__atomic_load_n(&w->idle, __ATOMIC_RELAXED) == 0) return;    /* only w itself writes 0 */
  if (__atomic_exchange_n(&w->idle, 0, __ATOMIC_SEQ_CST) == FIC_MT_IDLE) __atomic_sub_fetch(&fic_mt_sh.idle, 1, __ATOMIC_SEQ_CST);
  else __atomic_sub_fetch(&fic_mt_sh.waking, 1, __ATOMIC_SEQ_CST);
}

/* a worker's turn, its inbox read, a process in the queue: the spawn item it takes (home and kept items are its own from now on: *kept), or
   NULL */
static fic_mt_item *fic_mt_sh_take(fic_mt_worker *w, fic_mt_item **kept) {
  fic_mt_item *it;
  if (fic_rq_len != 0 && w->ran < FIC_MT_BUDGET) { fic_mt_sh_poke(); return NULL; }   /* its own work first */
  pthread_mutex_lock(&fic_mt_sh.mu);
  it = fic_mt_sh.head;
  if (it != NULL && fic_mt_sh_from(w) == 0) {
    fic_cproc *c = (fic_cproc *)it->c;
    fic_mt_sh.head = it->next; it->next = NULL;
    if (fic_mt_sh.head == NULL) fic_mt_sh.tail = NULL;
    __atomic_store_n(&fic_mt_sh.n, fic_mt_sh.n - 1, __ATOMIC_RELEASE);
    *kept = fic_mt_sh_kept(it);
    c->unstarted = NULL;
    __atomic_store_n(&c->home, fic_mt_self, __ATOMIC_RELEASE);
    __atomic_store_n(&w->live, w->live + 1, __ATOMIC_RELAXED);     /* written by its own thread only */
    w->ran = 0;
  } else it = NULL;
  pthread_mutex_unlock(&fic_mt_sh.mu);
  if ((it != NULL || fic_rq_len != 0) && fic_mt_sh_waits()) fic_mt_sh_poke();
  return it;
}
/* the steps of a worker's turn (fic_mt_left is the budget): its run queue; when that is empty and nothing came to the inbox, the next process of
   the shared queue, so a row of small processes needs one turn. 1 when it took one and so became active */
static int fic_mt_sh_run(fic_mt_worker *w, int active) {
  int first = 1, took = 0;
  for (;;) {
    fic_mt_item *it, *kept = NULL;
    if (!fic_mt_sh_waits()) w->ran = 0;
    else if ((first || fic_rq_len == 0) && (it = fic_mt_sh_take(w, &kept)) != NULL) {   /* this thread is the home of the process from now on */
      if (!active) { active = took = 1; __atomic_add_fetch(&fic_mt_busy_n, 1, __ATOMIC_ACQ_REL); }
      fic_mt_run_items(it, 1);                                     /* made, and counted off */
      fic_mt_run_items(kept, 0);                                   /* what was sent to it before, and a kill */
    }
    first = 0;
    if (fic_rq_len != 0) { size_t left = fic_mt_left; fic_sched_enqueue(NULL); w->ran += left - fic_mt_left; } else return took;
    if (fic_mt_left == 0 || fic_tm_len != 0 || !fic_mt_sh_waits() || __atomic_load_n(&w->head, __ATOMIC_RELAXED) != NULL
        || __atomic_load_n(&fic_mt_stop_flag, __ATOMIC_ACQUIRE)) return took;
  }
}
/* the end of a process, on its thread (fic_mt_waiters_close) */
static void fic_mt_sh_ended(void) {
  if (fic_mt_sh_on && fic_mt_self != 0) {
    fic_mt_worker *w = &fic_mt_ws[fic_mt_self - 1];
    __atomic_store_n(&w->live, w->live - 1, __ATOMIC_RELAXED);
  }
}

/* the stop, after the join (loop thread): the processes that never started, and what was kept with them */
static void fic_mt_sh_drop(void) {
  while (fic_mt_sh.head != NULL) {
    fic_mt_item *s = fic_mt_sh.head, *it = fic_mt_sh_kept(s);
    fic_mt_sh.head = s->next;
    ((fic_cproc *)s->c)->unstarted = NULL;
    while (it != NULL) { fic_mt_item *next = it->next; fic_mt_item_drop(it); it = next; }
    fic_mt_item_drop(s);
  }
  fic_mt_sh.tail = NULL; fic_mt_sh.n = 0; fic_mt_sh.idle = fic_mt_sh.waking = 0;
}
