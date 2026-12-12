/* fic_mt_ops.h -- T1c-3: send, await and kill in an MT program (fic_conc.h includes it in place of the ST fic_conc_send_entry; the ST
 * await and kill entries have no MT text). An operation on a record whose domain is on another thread is posted there (fic_mt_work.h);
 * on the running thread it is done at once by the same code (fic_mt_deliver.h), as T1c-2 did for every domain. A record's home, id and
 * kind never change after its spawn, so any thread may read them; its state, mailbox, process and waiters are read on its thread only. */
static void fic_conc_stop(fic_cproc *c);

/* send addr msg: a = the record, w = the message (crossed to the receiver here, delivered by its thread) */
static fic_word fic_conc_send_entry(fic_ref self, fic_word u) {
  fic_conc_op *o = FIC_CONC_OP(self);
  fic_cproc *c = (fic_cproc *)o->a;
  int isref = o->h.nptr == 3;
  int chan = c->kind == FIC_CONC_CHANNEL;
  uint32_t home = chan ? 0u : c->home;
  (void)u;
  __atomic_add_fetch(&fic_mt_n_sent, 1, __ATOMIC_RELAXED);
  if (isref) fic_mt_conc_msg(o, chan ? 0u : (uint32_t)c->id);      /* the count of the message is now the mail's */
  if (home == fic_mt_self) fic_mt_do_send(c, o->w, isref);
  else {
    fic_mt_item *it = fic_mt_item_new(FIC_MI_SEND);
    FIC_RC_DUP(&c->h); it->c = &c->h; it->w = o->w; it->isref = isref;
    fic_mt_post_to(home, it);
  }
  return FIC_CONC_UNIT_TASK;
}

/* await pid (R5): on pid's thread, the exit value at once or the waiter on its list; from another thread, the waiter is posted there
   and woken by a posted wake (the block's receive waits for it) */
static fic_word fic_conc_await_entry(fic_ref self, fic_word u) {
  fic_cproc *c = (fic_cproc *)FIC_CONC_OP(self)->a;
  fic_ref p;
  (void)u;
  if (c->home == fic_mt_self) {
    if (c->state != FIC_CONC_RUNNING) { FIC_RC_DUP(c->exitv); return fic_w_p(fic_task_succeed(fic_w_p(c->exitv), 1)); }
    p = fic_conc_cur();
    FIC_RC_DUP(p);
    fic_mt_waiter_add(c, p, fic_mt_self);
  } else {
    fic_mt_item *it = fic_mt_item_new(FIC_MI_AWAIT);
    p = fic_conc_cur();
    FIC_RC_DUP(p); it->p = p;
    FIC_RC_DUP(&c->h); it->c = &c->h;
    fic_mt_post_to(c->home, it);
  }
  return fic_w_p(fic_conc_block(&c->h, FIC_CONC_WAIT_AWAIT));
}

/* kill pid (R6): a process of another thread is killed by its thread (the killer goes on); a self kill stops the process after this
   operation (a block that nothing wakes) */
static fic_word fic_conc_kill_entry(fic_ref self, fic_word u) {
  fic_cproc *c = (fic_cproc *)FIC_CONC_OP(self)->a;
  (void)u;
  if (c->home != fic_mt_self) {
    fic_mt_item *it = fic_mt_item_new(FIC_MI_KILL);
    FIC_RC_DUP(&c->h); it->c = &c->h;
    fic_mt_post_to(c->home, it);
    return FIC_CONC_UNIT_TASK;
  }
  if (c->state != FIC_CONC_RUNNING) return FIC_CONC_UNIT_TASK;
  if (c->proc == fic_conc_cur()) {
    FIC_RC_DUP(c->killedv);
    fic_conc_end(c, FIC_CONC_KILLED, c->killedv);
    return fic_w_p(fic_conc_block(&c->h, FIC_CONC_WAIT_NEVER));
  }
  fic_mt_do_kill(c);
  return FIC_CONC_UNIT_TASK;
}
