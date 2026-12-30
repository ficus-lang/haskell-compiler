/* fmn_mt_reg.h -- T1c-3: the registry of fmn_conc.h (T1-D13) in an MT program (fmn_conc.h includes it in place of the ST functions).
 * Any thread makes records (spawn, newChannel), so the table, its sweep and the ids are under one mutex (never on a hot path: a spawn
 * or a channel). The sweep reads a record's state with an acquire load (its thread stores it with release at the end, fmn_conc_end) and
 * takes a record only by the exclusive rule (the registry is its last holder: FMN_SHARED | 1); every other holder let go with a release,
 * so the sweeping thread sees the record as its thread left it. The teardown reads the table after the workers are joined. */
static pthread_mutex_t fmn_conc_reg_mu = PTHREAD_MUTEX_INITIALIZER;

static void fmn_conc_reg_remove(size_t i) {
  fmn_ref last = fmn_conc_reg[--fmn_conc_nreg];
  if (i < fmn_conc_nreg) { fmn_conc_reg[i] = last; ((fmn_cproc *)last)->index = (uint32_t)i; }
}

/* drop the records of ended processes (and of channels) that only the registry still holds (under the lock) */
static void fmn_conc_sweep(void) {
#ifdef FMN_RC
  size_t i = 0;
  while (i < fmn_conc_nreg) {
    fmn_cproc *c = (fmn_cproc *)fmn_conc_reg[i];
    if ((c->kind == FMN_CONC_CHANNEL || __atomic_load_n(&c->state, __ATOMIC_ACQUIRE) != FMN_CONC_RUNNING) && FMN_RC_EXCL(&c->h)) {
      fmn_conc_reg_remove(i); FMN_RC_DROP(&c->h);
    }
    else i++;
  }
#endif
  fmn_conc_sweep_at = fmn_conc_nreg * 2 < 64 ? 64 : fmn_conc_nreg * 2;
}

static void fmn_conc_reg_add(fmn_ref cp) {                          /* consumes a count (under the lock) */
  if (fmn_conc_nreg >= fmn_conc_sweep_at) fmn_conc_sweep();
  if (fmn_conc_nreg == fmn_conc_capreg) {
    size_t cap = fmn_conc_capreg == 0 ? 64 : fmn_conc_capreg * 2;
    fmn_ref *r = (fmn_ref *)realloc(fmn_conc_reg, cap * sizeof(fmn_ref));
    if (r == NULL) fmn_oom();
    fmn_conc_reg = r; fmn_conc_capreg = cap;
  }
  ((fmn_cproc *)cp)->index = (uint32_t)fmn_conc_nreg;
  fmn_conc_reg[fmn_conc_nreg++] = cp;
}

/* a new record (owned) in the registry: shared from its birth (T1c-2), its thread 0 until a spawn places it */
static fmn_cproc *fmn_conc_record(uint32_t kind) {
  fmn_cproc *c = (fmn_cproc *)fmn_alloc(sizeof(fmn_cproc), FMN_TAG_CPROC, 7);
  c->proc = fmn_none(); c->qhead = fmn_none(); c->awaiters = fmn_none(); c->exitv = fmn_none(); c->killedv = fmn_none();
  c->wjust = fmn_none(); c->wnothing = fmn_none();
  c->qtail = NULL; c->id = __atomic_add_fetch(&fmn_conc_ids, 1, __ATOMIC_RELAXED); c->owner = 0;
  c->state = FMN_CONC_RUNNING; c->kind = kind; c->waiting = 0; c->timed_out = 0; c->epoch = 0;
  c->home = 0; c->waiters = NULL; c->unstarted = NULL;
  FMN_RC_DUP(&c->h);
  fmn_mt_conc_born(&c->h);
  pthread_mutex_lock(&fmn_conc_reg_mu);
  fmn_conc_reg_add(&c->h);
  pthread_mutex_unlock(&fmn_conc_reg_mu);
  return c;
}
