/* fmn_mt_ops.h -- T1c-3: send, await and kill in an MT program (fmn_conc.h includes it in place of the ST fmn_conc_send_entry; the ST
 * await and kill entries have no MT text). A send to or a kill of a record whose domain is on another thread is posted there
 * (fmn_mt_work.h); on the running thread it is done at once by the same code (fmn_mt_deliver.h), as T1c-2 did for every domain. A record's
 * id and kind never change after its spawn, so any thread may read them; its home is atomic, set once at its start (MT-F2: until then
 * fmn_mt_post_proc keeps the item, fmn_mt_shared.h), and its waiter list is atomic (MT-F1: await); its
 * state, mailbox and process are read on its thread only (the state also by the registry's sweep). */
static void fmn_conc_stop(fmn_cproc *c);

/* send addr msg: a = the record, w = the message (crossed to the receiver here, delivered by its thread) */
static fmn_word fmn_conc_send_entry(fmn_ref self, fmn_word u) {
  fmn_conc_op *o = FMN_CONC_OP(self);
  fmn_cproc *c = (fmn_cproc *)o->a;
  int isref = o->h.nptr == 3;
  int chan = c->kind == FMN_CONC_CHANNEL;
  uint32_t home = chan ? 0u : FMN_MT_HOME(c);
  (void)u;
  __atomic_add_fetch(&fmn_mt_n_sent, 1, __ATOMIC_RELAXED);
  if (isref) fmn_mt_conc_msg(o, chan ? 0u : (uint32_t)c->id);      /* the count of the message is now the mail's */
  if (home == fmn_mt_self) fmn_mt_do_send(c, o->w, isref);
  else {
    fmn_mt_item *it = fmn_mt_item_new(FMN_MI_SEND);
    FMN_RC_DUP(&c->h); it->c = &c->h; it->w = o->w; it->isref = isref;
    if (chan) fmn_mt_post_to(0u, it); else fmn_mt_post_proc(c, it);
  }
  return FMN_CONC_UNIT_TASK;
}

/* await pid (R5): any thread, without the thread of pid (fmn_mt_await.h) */
static fmn_word fmn_conc_await_entry(fmn_ref self, fmn_word u) {
  (void)u;
  return fmn_mt_await((fmn_cproc *)FMN_CONC_OP(self)->a);
}

/* kill pid (R6): a process of another thread is killed by its thread (the killer goes on); a self kill stops the process after this
   operation (a block that nothing wakes) */
static fmn_word fmn_conc_kill_entry(fmn_ref self, fmn_word u) {
  fmn_cproc *c = (fmn_cproc *)FMN_CONC_OP(self)->a;
  (void)u;
  if (FMN_MT_HOME(c) != fmn_mt_self) {
    fmn_mt_item *it = fmn_mt_item_new(FMN_MI_KILL);
    FMN_RC_DUP(&c->h); it->c = &c->h;
    fmn_mt_post_proc(c, it);
    return FMN_CONC_UNIT_TASK;
  }
  if (c->state != FMN_CONC_RUNNING) return FMN_CONC_UNIT_TASK;
  if (c->proc == fmn_conc_cur()) {
    FMN_RC_DUP(c->killedv);
    fmn_conc_end(c, FMN_CONC_KILLED, c->killedv);
    return fmn_w_p(fmn_conc_block(&c->h, FMN_CONC_WAIT_NEVER));
  }
  fmn_mt_do_kill(c);
  return FMN_CONC_UNIT_TASK;
}
