/* fic_mt_ops.h -- T1c-3: send, await and kill in an MT program (fic_conc.h includes it in place of the ST fic_conc_send_entry; the ST
 * await and kill entries have no MT text). A send to or a kill of a record whose domain is on another thread is posted there
 * (fic_mt_work.h); on the running thread it is done at once by the same code (fic_mt_deliver.h), as T1c-2 did for every domain. A record's
 * id and kind never change after its spawn, so any thread may read them; its home is atomic, set once at its start (MT-F2: until then
 * fic_mt_post_proc keeps the item, fic_mt_shared.h), and its waiter list is atomic (MT-F1: await); its
 * state, mailbox and process are read on its thread only (the state also by the registry's sweep). */
static void fic_conc_stop(fic_cproc *c);

/* send addr msg: a = the record, w = the message (crossed to the receiver here, delivered by its thread) */
static fic_word fic_conc_send_entry(fic_ref self, fic_word u) {
  fic_conc_op *o = FIC_CONC_OP(self);
  fic_cproc *c = (fic_cproc *)o->a;
  int isref = o->h.nptr == 3;
  int chan = c->kind == FIC_CONC_CHANNEL;
  uint32_t home = chan ? 0u : FIC_MT_HOME(c);
  (void)u;
  __atomic_add_fetch(&fic_mt_n_sent, 1, __ATOMIC_RELAXED);
  if (isref) fic_mt_conc_msg(o, chan ? 0u : (uint32_t)c->id);      /* the count of the message is now the mail's */
  if (home == fic_mt_self) fic_mt_do_send(c, o->w, isref);
  else {
    fic_mt_item *it = fic_mt_item_new(FIC_MI_SEND);
    FIC_RC_DUP(&c->h); it->c = &c->h; it->w = o->w; it->isref = isref;
    if (chan) fic_mt_post_to(0u, it); else fic_mt_post_proc(c, it);
  }
  return FIC_CONC_UNIT_TASK;
}

/* await pid (R5): any thread, without the thread of pid (fic_mt_await.h) */
static fic_word fic_conc_await_entry(fic_ref self, fic_word u) {
  (void)u;
  return fic_mt_await((fic_cproc *)FIC_CONC_OP(self)->a);
}

/* kill pid (R6): a process of another thread is killed by its thread (the killer goes on); a self kill stops the process after this
   operation (a block that nothing wakes) */
static fic_word fic_conc_kill_entry(fic_ref self, fic_word u) {
  fic_cproc *c = (fic_cproc *)FIC_CONC_OP(self)->a;
  (void)u;
  if (FIC_MT_HOME(c) != fic_mt_self) {
    fic_mt_item *it = fic_mt_item_new(FIC_MI_KILL);
    FIC_RC_DUP(&c->h); it->c = &c->h;
    fic_mt_post_proc(c, it);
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
