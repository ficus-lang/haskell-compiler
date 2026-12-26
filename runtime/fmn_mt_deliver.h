/* fmn_mt_deliver.h -- T1c-3: the work of the items of fmn_mt_work.h, done on the thread of the receiving domain (fmn_conc.h includes it
 * after the kill when FMN_MT is defined). Each one is also what an operation does at once when its target is on the running thread
 * (fmn_mt_ops.h, fmn_mt_spawn.h). Every delivery runs "as" the receiving domain (FMN_MT_DOM_PUSH: the owner check of FMN_CHECK). */

/* a message (crossed to the receiver already; consumed): appended to the mailbox, the owner woken if it waits; a channel's goes to the
   effect manager (loop thread). A process that ended drops it (counted, as T1a) */
static void fmn_mt_do_send(fmn_cproc *c, fmn_word m, int isref) {
  if (c->kind == FMN_CONC_CHANNEL) {
    FMN_MT_DOM_PUSH(0u);
    if (fmn_conc_router_ref == NULL) { __atomic_add_fetch(&fmn_mt_n_dropped, 1, __ATOMIC_RELAXED); if (isref) FMN_RC_DROP(m.p); FMN_MT_DOM_POP(); return; }
    fmn_conc_append(c, fmn_mail_new(FMN_MAIL_SELF, m, FMN_W_UNIT, isref));
    FMN_RC_DUP(&c->h);
    fmn_sched_raw_send(((fmn_router *)fmn_conc_router_ref)->proc, fmn_mail_new(FMN_MAIL_SELF, fmn_w_p(&c->h), FMN_W_UNIT, 1));
    FMN_MT_DOM_POP();
    return;
  }
  FMN_MT_DOM_PUSH((uint32_t)c->id);
  if (c->state != FMN_CONC_RUNNING) {
    __atomic_add_fetch(&fmn_mt_n_dropped, 1, __ATOMIC_RELAXED);
    if (isref) FMN_RC_DROP(m.p);
    FMN_MT_DOM_POP();
    return;
  }
  fmn_conc_append(c, fmn_mail_new(FMN_MAIL_SELF, m, FMN_W_UNIT, isref));
  if (c->waiting != 0) {                                             /* the owner waits: queue it (R3) */
    fmn_proc *p = (fmn_proc *)c->proc;
    if (c->waiting == FMN_CONC_WAIT_WITHIN && p->timer >= 0) fmn_sched_bind_async(p, NULL);   /* the message comes first: no timeout */
    c->waiting = 0; c->timed_out = 0;
    FMN_RC_DUP(&p->h);
    fmn_conc_wake(&p->h, FMN_W_UNIT, 0);
    FMN_RC_DROP(&p->h);
  }
  FMN_MT_DOM_POP();
}

/* the process of a spawn (the body crossed to its domain already; consumed), made by its own thread and queued there */
static void fmn_mt_do_spawn(fmn_cproc *c, fmn_ref body) {
  fmn_ref root, p;
  fmn_conc_op *fin;
  FMN_MT_DOM_PUSH((uint32_t)c->id);
  fin = (fmn_conc_op *)fmn_alloc(sizeof(fmn_conc_op), FMN_TAG_CLOSURE, 2);
  fin->code = &fmn_conc_finish_code; FMN_RC_DUP(&c->h); fin->a = &c->h; fin->b = fmn_none(); fin->r = NULL; fin->w = FMN_W_UNIT;
  FMN_RC_DUP(&c->h);
  root = fmn_task_and_then(&fin->h, fmn_task_and_then(body, fmn_task_succeed(fmn_w_p(&c->h), 1)));
  p = fmn_proc_new(root);
  ((fmn_proc *)p)->id = -((fmn_proc *)p)->id - 1;
  c->owner = ((fmn_proc *)p)->id;
  FMN_RC_DUP(p); fmn_conc_set(&c->proc, p);
  fmn_sched_enqueue(p);                                              /* queued: the parent (or the inbox) goes on (R2) */
  FMN_MT_DOM_POP();
}

/* the kill of another process (R6): stopped and ended by its own thread (a no-op once it ended) */
static void fmn_mt_do_kill(fmn_cproc *c) {
  if (c->state != FMN_CONC_RUNNING) return;
  FMN_MT_DOM_PUSH((uint32_t)c->id);
  fmn_conc_stop(c);
  FMN_RC_DUP(c->killedv);
  fmn_conc_end(c, FMN_CONC_KILLED, c->killedv);
  FMN_MT_DOM_POP();
}

/* E2's kill (fmn_sched_bind) of a process of this thread, asked by another (q's count comes with the item). MT-F1b: the mailbox is given
   up here too, as in fmn_mt_proc_done: the asking thread may drop q last, and must find only statics below it */
static void fmn_mt_do_ekill(fmn_ref qr) {
  fmn_proc *q = (fmn_proc *)qr;
  fmn_ref root = q->root, stack = q->stack, mbox = q->mbox;
  FMN_MT_DOM_PUSH_OF(qr);
  if (q->timer >= 0) fmn_sched_bind_async(q, NULL);
  q->seq++;
  q->root = fmn_none(); q->stack = fmn_none(); q->mbox = fmn_none(); q->mtail = NULL;
  FMN_RC_DROP(root); FMN_RC_DROP(stack); FMN_RC_DROP(mbox);
  FMN_RC_DROP(qr);
  FMN_MT_DOM_POP();
}

/* a binding's result (or a cancel's answer) for a process of this thread */
static void fmn_mt_do_resume(fmn_mt_item *it) {
  fmn_proc *p = (fmn_proc *)it->p;
  FMN_MT_DOM_PUSH_OF(it->p);
  if (p->timer == FMN_MT_TIMER_POSTED && p->seq == it->seq) {
    p->timer = -1;
    fmn_sched_resume(p, it->ok ? fmn_task_succeed(it->w, it->isref) : fmn_task_fail(it->w, it->isref));
  } else if (it->isref) FMN_RC_DROP(it->w.p);
  it->isref = 0;
  FMN_RC_DROP(it->p); it->p = NULL;
  FMN_MT_DOM_POP();
}

static void fmn_mt_deliver(fmn_mt_item *it) {
  switch (it->kind) {
  case FMN_MI_SEND: fmn_mt_do_send((fmn_cproc *)it->c, it->w, it->isref); break;
  case FMN_MI_SPAWN: fmn_mt_do_spawn((fmn_cproc *)it->c, it->p); it->p = NULL; break;
  case FMN_MI_KILL: fmn_mt_do_kill((fmn_cproc *)it->c); break;
  case FMN_MI_WAKE:
    FMN_MT_DOM_PUSH_OF(it->p);
    fmn_conc_wake(it->p, it->w, 1);
    FMN_RC_DROP(it->p); it->p = NULL;
    FMN_MT_DOM_POP();
    break;
  case FMN_MI_BIND: fmn_mt_proxy_start(it); break;
  case FMN_MI_RESUME: fmn_mt_do_resume(it); break;
  case FMN_MI_CANCEL: fmn_mt_proxy_cancel(it); break;
  case FMN_MI_EKILL: fmn_mt_do_ekill(it->p); it->p = NULL; break;
  default: fprintf(stderr, "internal: an item of kind %u\n", (unsigned)it->kind); abort();
  }
  if (it->c != NULL) FMN_RC_DROP(it->c);                             /* the item's count of the record */
}

/* the counters of the workers, into fmn_conc.h's (teardown, after the join) */
static void fmn_mt_conc_fold(void) {
  fmn_conc_n_spawned += fmn_mt_n_spawned; fmn_conc_n_sent += fmn_mt_n_sent; fmn_conc_n_dropped += fmn_mt_n_dropped;
  fmn_mt_n_spawned = fmn_mt_n_sent = fmn_mt_n_dropped = 0;
}
