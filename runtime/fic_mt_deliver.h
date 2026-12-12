/* fic_mt_deliver.h -- T1c-3: the work of the items of fic_mt_work.h, done on the thread of the receiving domain (fic_conc.h includes it
 * after the kill when FIC_MT is defined). Each one is also what an operation does at once when its target is on the running thread
 * (fic_mt_ops.h, fic_mt_spawn.h). Every delivery runs "as" the receiving domain (FIC_MT_DOM_PUSH: the owner check of FIC_CHECK). */

/* a message (crossed to the receiver already; consumed): appended to the mailbox, the owner woken if it waits; a channel's goes to the
   effect manager (loop thread). A process that ended drops it (counted, as T1a) */
static void fic_mt_do_send(fic_cproc *c, fic_word m, int isref) {
  if (c->kind == FIC_CONC_CHANNEL) {
    FIC_MT_DOM_PUSH(0u);
    if (fic_conc_router_ref == NULL) { __atomic_add_fetch(&fic_mt_n_dropped, 1, __ATOMIC_RELAXED); if (isref) FIC_RC_DROP(m.p); FIC_MT_DOM_POP(); return; }
    fic_conc_append(c, fic_mail_new(FIC_MAIL_SELF, m, FIC_W_UNIT, isref));
    FIC_RC_DUP(&c->h);
    fic_sched_raw_send(((fic_router *)fic_conc_router_ref)->proc, fic_mail_new(FIC_MAIL_SELF, fic_w_p(&c->h), FIC_W_UNIT, 1));
    FIC_MT_DOM_POP();
    return;
  }
  FIC_MT_DOM_PUSH((uint32_t)c->id);
  if (c->state != FIC_CONC_RUNNING) {
    __atomic_add_fetch(&fic_mt_n_dropped, 1, __ATOMIC_RELAXED);
    if (isref) FIC_RC_DROP(m.p);
    FIC_MT_DOM_POP();
    return;
  }
  fic_conc_append(c, fic_mail_new(FIC_MAIL_SELF, m, FIC_W_UNIT, isref));
  if (c->waiting != 0) {                                             /* the owner waits: queue it (R3) */
    fic_proc *p = (fic_proc *)c->proc;
    if (c->waiting == FIC_CONC_WAIT_WITHIN && p->timer >= 0) fic_sched_bind_async(p, NULL);   /* the message comes first: no timeout */
    c->waiting = 0; c->timed_out = 0;
    FIC_RC_DUP(&p->h);
    fic_conc_wake(&p->h, FIC_W_UNIT, 0);
    FIC_RC_DROP(&p->h);
  }
  FIC_MT_DOM_POP();
}

/* the process of a spawn (the body crossed to its domain already; consumed), made by its own thread and queued there */
static void fic_mt_do_spawn(fic_cproc *c, fic_ref body) {
  fic_ref root, p;
  fic_conc_op *fin;
  FIC_MT_DOM_PUSH((uint32_t)c->id);
  fin = (fic_conc_op *)fic_alloc(sizeof(fic_conc_op), FIC_TAG_CLOSURE, 2);
  fin->code = &fic_conc_finish_code; FIC_RC_DUP(&c->h); fin->a = &c->h; fin->b = fic_none(); fin->r = NULL; fin->w = FIC_W_UNIT;
  FIC_RC_DUP(&c->h);
  root = fic_task_and_then(&fin->h, fic_task_and_then(body, fic_task_succeed(fic_w_p(&c->h), 1)));
  p = fic_proc_new(root);
  ((fic_proc *)p)->id = -((fic_proc *)p)->id - 1;
  c->owner = ((fic_proc *)p)->id;
  FIC_RC_DUP(p); fic_conc_set(&c->proc, p);
  fic_sched_enqueue(p);                                              /* queued: the parent (or the inbox) goes on (R2) */
  FIC_MT_DOM_POP();
}

/* the kill of another process (R6): stopped and ended by its own thread (a no-op once it ended) */
static void fic_mt_do_kill(fic_cproc *c) {
  if (c->state != FIC_CONC_RUNNING) return;
  FIC_MT_DOM_PUSH((uint32_t)c->id);
  fic_conc_stop(c);
  FIC_RC_DUP(c->killedv);
  fic_conc_end(c, FIC_CONC_KILLED, c->killedv);
  FIC_MT_DOM_POP();
}

/* an await from another thread (p and its count come with the item): the exit value at once, or the waiter put on the list */
static void fic_mt_do_await(fic_cproc *c, fic_ref p, uint32_t from) {
  if (c->state != FIC_CONC_RUNNING) {
    fic_mt_item *it = fic_mt_item_new(FIC_MI_WAKE);
    FIC_RC_DUP(c->exitv); it->w = fic_w_p(c->exitv); it->isref = 1; it->p = p;
    fic_mt_post_to(from, it);
    return;
  }
  fic_mt_waiter_add(c, p, from);
}

/* E2's kill (fic_sched_bind) of a process of this thread, asked by another (q's count comes with the item) */
static void fic_mt_do_ekill(fic_ref qr) {
  fic_proc *q = (fic_proc *)qr;
  fic_ref root = q->root, stack = q->stack;
  FIC_MT_DOM_PUSH_OF(qr);
  if (q->timer >= 0) fic_sched_bind_async(q, NULL);
  q->seq++;
  q->root = fic_none(); q->stack = fic_none();
  FIC_RC_DROP(root); FIC_RC_DROP(stack);
  FIC_RC_DROP(qr);
  FIC_MT_DOM_POP();
}

/* a binding's result (or a cancel's answer) for a process of this thread */
static void fic_mt_do_resume(fic_mt_item *it) {
  fic_proc *p = (fic_proc *)it->p;
  FIC_MT_DOM_PUSH_OF(it->p);
  if (p->timer == FIC_MT_TIMER_POSTED && p->seq == it->seq) {
    p->timer = -1;
    fic_sched_resume(p, it->ok ? fic_task_succeed(it->w, it->isref) : fic_task_fail(it->w, it->isref));
  } else if (it->isref) FIC_RC_DROP(it->w.p);
  it->isref = 0;
  FIC_RC_DROP(it->p); it->p = NULL;
  FIC_MT_DOM_POP();
}

static void fic_mt_deliver(fic_mt_item *it) {
  switch (it->kind) {
  case FIC_MI_SEND: fic_mt_do_send((fic_cproc *)it->c, it->w, it->isref); break;
  case FIC_MI_SPAWN: fic_mt_do_spawn((fic_cproc *)it->c, it->p); it->p = NULL; break;
  case FIC_MI_KILL: fic_mt_do_kill((fic_cproc *)it->c); break;
  case FIC_MI_AWAIT: fic_mt_do_await((fic_cproc *)it->c, it->p, it->from); it->p = NULL; break;
  case FIC_MI_WAKE:
    FIC_MT_DOM_PUSH_OF(it->p);
    fic_conc_wake(it->p, it->w, 1);
    FIC_RC_DROP(it->p); it->p = NULL;
    FIC_MT_DOM_POP();
    break;
  case FIC_MI_BIND: fic_mt_proxy_start(it); break;
  case FIC_MI_RESUME: fic_mt_do_resume(it); break;
  case FIC_MI_CANCEL: fic_mt_proxy_cancel(it); break;
  case FIC_MI_CALL: FIC_MT_DOM_PUSH(0u); fic_sched_enqueue(it->p); it->p = NULL; FIC_MT_DOM_POP(); break;   /* fic_mt_call.h */
  case FIC_MI_EKILL: fic_mt_do_ekill(it->p); it->p = NULL; break;
  default: fprintf(stderr, "internal: an item of kind %u\n", (unsigned)it->kind); abort();
  }
  if (it->c != NULL) FIC_RC_DROP(it->c);                             /* the item's count of the record */
}

/* the counters of the workers, into fic_conc.h's (teardown, after the join) */
static void fic_mt_conc_fold(void) {
  fic_conc_n_spawned += fic_mt_n_spawned; fic_conc_n_sent += fic_mt_n_sent; fic_conc_n_dropped += fic_mt_n_dropped;
  fic_mt_n_spawned = fic_mt_n_sent = fic_mt_n_dropped = 0;
}
