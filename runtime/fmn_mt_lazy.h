/* fmn_mt_lazy.h -- T1c-2 (docs/T1C-REFRESH.md section 1, LAZY-1; docs/LAZY-DESIGN.md): lazyValue in an MT program (fmn_lazy.h includes
 * it in place of the ST fmn_lazy_value when FMN_MT is defined).
 * A LOCAL cell (count without FMN_SHARED) is reachable from one domain, so from one thread: the ST force, unchanged. A SHARED cell (the
 * crossing walk reached it, or it is below a global made sticky: fmn_mt_cross.h) may be forced by several domains: the state goes from
 * THUNK to FORCING by a CAS, so one forcer calls the thunk; the value it stores is marked shared (the cell holds it for every domain;
 * a shared object never points to a local one), and the state becomes VALUE by a release store, which a reader's acquire load of the
 * state pairs with before it reads the slot. A forcer that finds FORCING: if it is the thread that forces (the thunk needs its own
 * value) the reentrancy crash, as in ST mode, also when the cycle goes over several threads (below); otherwise it waits for VALUE (T1c-3: parked on a condition variable, below). `spare` holds the forcing thread's number while the state is FORCING. */
#include <pthread.h>
/* T1c-3: a thread that finds FORCING sets PARKED (FORCING with a waiter) and sleeps on one condition variable (forces of a shared cell by
   two threads at once are rare); the forcer's exchange to VALUE sees PARKED and wakes them all. The waiter holds the mutex from its look
   at the state to its wait, so the broadcast cannot come between. A wait parks the worker thread, so every domain of that worker waits:
   pure code is never suspended in the middle (no continuations). */
#define FMN_MT_LAZY_PARKED 7u
static pthread_mutex_t fmn_mt_lazy_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fmn_mt_lazy_cv = PTHREAD_COND_INITIALIZER;
/* this thread's number: 1 the program's thread, a worker's index + 1 (fmn_mt_worker_main sets it). Not a running count: a native .gui can
   start its workers again and again in one process (T1c-4 review N1), and the table below has one entry per number */
static FMN_TLS uint32_t fmn_mt_lazy_me = 1;
#define FMN_MT_LAZY_ME_SET(index) (fmn_mt_lazy_me = (index) + 1u)

/* T1c-3 review S2: a cycle of forces over several threads (two thunks that need each other's cell) parks them all, where one thread
   has the reentrancy crash. So a thread that parks is written down with its cell (under the mutex, until it has woken), and before it
   parks it follows the chain: the forcer of its cell, the cell that thread is parked on, the forcer of that one, and so on. A link
   counts only while its cell has no value yet. If the chain comes back to this thread, every thread of it waits for this one, which is
   about to wait: the crash of ST mode. Exact in both directions: the last thread of a cycle to take the mutex finds all the others
   written down, and a link whose thread can go on ends the chain. Only a force that parks pays for it. */
#define FMN_MT_LAZY_MAXT 264u                                        /* more than the threads that run Firmiana code (FMN_MT_HOMES) */
static fmn_lazy *fmn_mt_lazy_on[FMN_MT_LAZY_MAXT];                   /* by thread number: the cell it is parked on */
static int fmn_mt_lazy_cycle(fmn_lazy *z, uint32_t me) {             /* under the mutex */
  for (;;) {
    uint32_t t, st = __atomic_load_n(&z->state, __ATOMIC_ACQUIRE);
    if (st != FMN_LAZY_FORCING && st != FMN_MT_LAZY_PARKED) return 0;
    while ((t = __atomic_load_n(&z->spare, __ATOMIC_RELAXED)) == 0) { }     /* the forcer stores its number right after its CAS */
    if (t == me) return 1;
    if (t >= FMN_MT_LAZY_MAXT || fmn_mt_lazy_on[t] == NULL) return 0;       /* its forcer runs */
    z = fmn_mt_lazy_on[t];
  }
}

static FMN_UNUSED fmn_word fmn_lazy_value(fmn_ref c, int isref) {
  fmn_lazy *z = (fmn_lazy *)c;
  fmn_word v;
  uint32_t st;
#ifdef FMN_RC                                                        /* --no-rc: no crossing walk marks a cell, so every cell takes the shared force */
  if ((int32_t)FMN_RC_READ(c) >= 0) {                                /* a local cell: the ST force */
    if (z->state == FMN_LAZY_VALUE) {
      v = z->slot;
      if (isref) FMN_RC_DUP(v.p);
      return v;
    }
    if (z->state != FMN_LAZY_THUNK) fmn_lazy_crash();
    {
      fmn_ref f = z->slot.p;
      z->state = FMN_LAZY_FORCING; z->h.nptr = 0; z->slot = fmn_w_p(NULL);
      v = fmn_ap1_own(f, 0u, fmn_w_b(0));        /* the thunk's call consumes it: the cell held its only count */
      z->slot = v; z->h.nptr = isref ? 1 : 0; z->state = FMN_LAZY_VALUE;
      if (isref) FMN_RC_DUP(v.p);
      return v;
    }
  }
#endif
  st = __atomic_load_n(&z->state, __ATOMIC_ACQUIRE);
  if (st == FMN_LAZY_THUNK) {
    uint32_t want = FMN_LAZY_THUNK;
    if (__atomic_compare_exchange_n(&z->state, &want, (uint32_t)FMN_LAZY_FORCING, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
      fmn_ref f = z->slot.p;
      __atomic_store_n(&z->spare, fmn_mt_lazy_me, __ATOMIC_RELAXED);
      z->h.nptr = 0; z->slot = fmn_w_p(NULL);
      v = fmn_ap1_own(f, 0u, fmn_w_b(0));        /* the thunk (shared) is consumed: the cell held one count */
#ifdef FMN_RC
      if (isref) fmn_mt_share(v.p);              /* the cell's value is every domain's */
#endif
      z->slot = v; z->h.nptr = isref ? 1 : 0;
      if (__atomic_exchange_n(&z->state, (uint32_t)FMN_LAZY_VALUE, __ATOMIC_ACQ_REL) == FMN_MT_LAZY_PARKED) {
        pthread_mutex_lock(&fmn_mt_lazy_mu); pthread_cond_broadcast(&fmn_mt_lazy_cv); pthread_mutex_unlock(&fmn_mt_lazy_mu);   /* T1c-3 */
      }
      if (isref) FMN_RC_DUP(v.p);
      return v;
    }
    st = want;
  }
  if (st == FMN_LAZY_FORCING || st == FMN_MT_LAZY_PARKED) {
    uint32_t me = fmn_mt_lazy_me;
    if (__atomic_load_n(&z->spare, __ATOMIC_RELAXED) == me) fmn_lazy_crash();
    pthread_mutex_lock(&fmn_mt_lazy_mu);                             /* T1c-3: park until the forcer's broadcast */
    if (fmn_mt_lazy_cycle(z, me)) { pthread_mutex_unlock(&fmn_mt_lazy_mu); fmn_lazy_crash(); }
    if (me < FMN_MT_LAZY_MAXT) fmn_mt_lazy_on[me] = z;
    for (;;) {
      st = __atomic_load_n(&z->state, __ATOMIC_ACQUIRE);
      if (st == FMN_LAZY_FORCING) {
        uint32_t want = FMN_LAZY_FORCING;
        __atomic_compare_exchange_n(&z->state, &want, (uint32_t)FMN_MT_LAZY_PARKED, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
        continue;
      }
      if (st != FMN_MT_LAZY_PARKED) break;
      pthread_cond_wait(&fmn_mt_lazy_cv, &fmn_mt_lazy_mu);
    }
    if (me < FMN_MT_LAZY_MAXT) fmn_mt_lazy_on[me] = NULL;
    pthread_mutex_unlock(&fmn_mt_lazy_mu);
  }
  if (st != FMN_LAZY_VALUE) fmn_lazy_crash();
  v = z->slot;
  if (isref) FMN_RC_DUP(v.p);
  return v;
}
