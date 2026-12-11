/* fic_mt_spawn.h -- T1c-2: spawnRaw killed body (a = killed, b = body) in an MT program (fic_conc.h includes it in place of the ST
 * fic_conc_spawn_entry; see fic_mt_conc.h). The first spawn makes the globals sticky (fic_mt_stick_globals, T1c-1 review S1: not at
 * fic_init, so a program that never spawns does not pay the walk). The body crosses to the new domain; the process and its first
 * task are made as the new domain's. */
static fic_word fic_conc_spawn_entry(fic_ref self, fic_word u) {
  fic_conc_op *o = FIC_CONC_OP(self);
  fic_cproc *c;
  fic_ref root, p, body;
  fic_conc_op *fin;
  uint32_t dom;
  (void)u;
  fic_mt_stick_globals();
  c = fic_conc_record(FIC_CONC_PROCESS);
  dom = (uint32_t)c->id;
  fic_conc_set(&c->killedv, fic_mt_conc_shared(fic_mt_conc_take(self, &o->a)));
  body = fic_mt_conc_take(self, &o->b);
#ifdef FIC_RC
  fic_cross_to(body, dom); fic_mt_conc_count();
#endif
  FIC_MT_DOM_PUSH(dom);
  fin = (fic_conc_op *)fic_alloc(sizeof(fic_conc_op), FIC_TAG_CLOSURE, 2);
  fin->code = &fic_conc_finish_code; FIC_RC_DUP(&c->h); fin->a = &c->h; fin->b = fic_none(); fin->r = NULL; fin->w = FIC_W_UNIT;
  FIC_RC_DUP(&c->h);
  root = fic_task_and_then(&fin->h, fic_task_and_then(body, fic_task_succeed(fic_w_p(&c->h), 1)));
  p = fic_proc_new(root);
  ((fic_proc *)p)->id = -((fic_proc *)p)->id - 1;
  c->owner = ((fic_proc *)p)->id;
  FIC_RC_DUP(p); fic_conc_set(&c->proc, p);
  fic_conc_n_spawned++;
  fic_sched_enqueue(p);                                              /* queued: the parent goes on (R2) */
  FIC_MT_DOM_POP();
  return fic_w_p(fic_task_succeed(fic_w_p(&c->h), 1));
}
