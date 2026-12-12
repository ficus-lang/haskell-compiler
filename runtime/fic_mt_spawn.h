/* fic_mt_spawn.h -- T1c-2, T1c-3: spawnRaw killed body (a = killed, b = body) in an MT program (fic_conc.h includes it in place of the ST
 * fic_conc_spawn_entry; see fic_mt_conc.h). The first spawn (always on the loop thread: before it only the app's domain runs) starts
 * the workers (fic_mt_workers_start) and makes the globals sticky (fic_mt_stick_globals, T1c-1 review S1: not at fic_init, so a program
 * that never spawns does not pay the walk). The new domain gets its thread (fic_mt_place), the body crosses to it, and the process and
 * its first task are made by that thread (fic_mt_do_spawn: at once when it is this one, else posted). The Pid is returned at once. */
static fic_word fic_conc_spawn_entry(fic_ref self, fic_word u) {
  fic_conc_op *o = FIC_CONC_OP(self);
  fic_cproc *c;
  fic_ref body;
  uint32_t home;
  (void)u;
  fic_mt_workers_start();
  fic_mt_stick_globals();
  c = fic_conc_record(FIC_CONC_PROCESS);
  home = fic_mt_place();
  c->home = home;
  fic_conc_set(&c->killedv, fic_mt_conc_shared(fic_mt_conc_take(self, &o->a)));
  body = fic_mt_conc_take(self, &o->b);
#ifdef FIC_RC
  fic_cross_to(body, (uint32_t)c->id); fic_mt_conc_count();
#endif
  __atomic_add_fetch(&fic_mt_n_spawned, 1, __ATOMIC_RELAXED);
  if (home == fic_mt_self) fic_mt_do_spawn(c, body);
  else {
    fic_mt_item *it = fic_mt_item_new(FIC_MI_SPAWN);
    FIC_RC_DUP(&c->h); it->c = &c->h; it->p = body;
    fic_mt_post_to(home, it);
  }
  return fic_w_p(fic_task_succeed(fic_w_p(&c->h), 1));
}
