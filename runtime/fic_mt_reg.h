/* fic_mt_reg.h -- T1c-3: the registry of fic_conc.h (T1-D13) in an MT program (fic_conc.h includes it in place of the ST functions).
 * Any thread makes records (spawn, newChannel), so the table, its sweep and the ids are under one mutex (never on a hot path: a spawn
 * or a channel). The sweep reads a record's state with an acquire load (its thread stores it with release at the end, fic_conc_end) and
 * takes a record only by the exclusive rule (the registry is its last holder: FIC_SHARED | 1); every other holder let go with a release,
 * so the sweeping thread sees the record as its thread left it. The teardown reads the table after the workers are joined. */
static pthread_mutex_t fic_conc_reg_mu = PTHREAD_MUTEX_INITIALIZER;

static void fic_conc_reg_remove(size_t i) {
  fic_ref last = fic_conc_reg[--fic_conc_nreg];
  if (i < fic_conc_nreg) { fic_conc_reg[i] = last; ((fic_cproc *)last)->index = (uint32_t)i; }
}

/* drop the records of ended processes (and of channels) that only the registry still holds (under the lock) */
static void fic_conc_sweep(void) {
#ifdef FIC_RC
  size_t i = 0;
  while (i < fic_conc_nreg) {
    fic_cproc *c = (fic_cproc *)fic_conc_reg[i];
    if ((c->kind == FIC_CONC_CHANNEL || __atomic_load_n(&c->state, __ATOMIC_ACQUIRE) != FIC_CONC_RUNNING) && FIC_RC_EXCL(&c->h)) {
      fic_conc_reg_remove(i); FIC_RC_DROP(&c->h);
    }
    else i++;
  }
#endif
  fic_conc_sweep_at = fic_conc_nreg * 2 < 64 ? 64 : fic_conc_nreg * 2;
}

static void fic_conc_reg_add(fic_ref cp) {                          /* consumes a count (under the lock) */
  if (fic_conc_nreg >= fic_conc_sweep_at) fic_conc_sweep();
  if (fic_conc_nreg == fic_conc_capreg) {
    size_t cap = fic_conc_capreg == 0 ? 64 : fic_conc_capreg * 2;
    fic_ref *r = (fic_ref *)realloc(fic_conc_reg, cap * sizeof(fic_ref));
    if (r == NULL) abort();
    fic_conc_reg = r; fic_conc_capreg = cap;
  }
  ((fic_cproc *)cp)->index = (uint32_t)fic_conc_nreg;
  fic_conc_reg[fic_conc_nreg++] = cp;
}

/* a new record (owned) in the registry: shared from its birth (T1c-2), its thread 0 until a spawn places it */
static fic_cproc *fic_conc_record(uint32_t kind) {
  fic_cproc *c = (fic_cproc *)fic_alloc(sizeof(fic_cproc), FIC_TAG_CPROC, 7);
  c->proc = fic_none(); c->qhead = fic_none(); c->awaiters = fic_none(); c->exitv = fic_none(); c->killedv = fic_none();
  c->wjust = fic_none(); c->wnothing = fic_none();
  c->qtail = NULL; c->id = __atomic_add_fetch(&fic_conc_ids, 1, __ATOMIC_RELAXED); c->owner = 0;
  c->state = FIC_CONC_RUNNING; c->kind = kind; c->waiting = 0; c->timed_out = 0; c->epoch = 0;
  c->home = 0; c->waiters = NULL; c->unstarted = NULL;
  FIC_RC_DUP(&c->h);
  fic_mt_conc_born(&c->h);
  pthread_mutex_lock(&fic_conc_reg_mu);
  fic_conc_reg_add(&c->h);
  pthread_mutex_unlock(&fic_conc_reg_mu);
  return c;
}
