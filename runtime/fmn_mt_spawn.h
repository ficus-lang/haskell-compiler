/* fmn_mt_spawn.h -- T1c-2, T1c-3: spawnRaw killed body (a = killed, b = body) in an MT program (fmn_conc.h includes it in place of the ST
 * fmn_conc_spawn_entry; see fmn_mt_conc.h). The first spawn (always on the loop thread: before it only the app's domain runs) starts
 * the workers (fmn_mt_workers_start) and makes the globals sticky (fmn_mt_stick_globals, T1c-1 review S1: not at fmn_init, so a program
 * that never spawns does not pay the walk). The body crosses to the new domain. With workers the process waits in the shared queue
 * (MT-F2, fmn_mt_shared.h) for the worker that will be its thread; with FMN_MT_PIN=1 its thread is chosen here (fmn_mt_place). That thread makes
 * the process and its first task (fmn_mt_do_spawn: at once when it is this one). The Pid is returned at once. */
static fmn_word fmn_conc_spawn_entry(fmn_ref self, fmn_word u) {
  fmn_conc_op *o = FMN_CONC_OP(self);
  fmn_cproc *c;
  fmn_ref body;
  uint32_t home;
  int shared;
  (void)u;
  fmn_mt_workers_start();
  fmn_mt_stick_globals();
  c = fmn_conc_record(FMN_CONC_PROCESS);
  shared = fmn_mt_nw != 0 && fmn_mt_sh_on;
  home = shared ? FMN_MT_UNSTARTED : fmn_mt_place();
  __atomic_store_n(&c->home, home, __ATOMIC_RELAXED);              /* nobody else knows c yet */
  fmn_conc_set(&c->killedv, fmn_mt_conc_shared(fmn_mt_conc_take(self, &o->a)));
  body = fmn_mt_conc_take(self, &o->b);
#ifdef FMN_RC
  fmn_cross_to(body, (uint32_t)c->id); fmn_mt_conc_count();
#endif
  __atomic_add_fetch(&fmn_mt_n_spawned, 1, __ATOMIC_RELAXED);
  if (home == fmn_mt_self) fmn_mt_do_spawn(c, body);
  else {
    fmn_mt_item *it = fmn_mt_item_new(FMN_MI_SPAWN);
    FMN_RC_DUP(&c->h); it->c = &c->h; it->p = body;
    if (shared) fmn_mt_sh_push(c, it); else fmn_mt_post_to(home, it);
  }
  return fmn_w_p(fmn_task_succeed(fmn_w_p(&c->h), 1));
}
