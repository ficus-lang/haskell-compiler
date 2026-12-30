/* fmn_mt_owner.h -- T1c-2 (docs/T1C-REFRESH.md section 3 and slice T1c-2): the owner check of the MT runtime. Not a header of its own:
 * fmn_rt.h includes it after fmn_mt_base.h when FMN_MT is defined. Without FMN_CHECK every macro below is empty (no code, no data).
 *
 * The invariant of the MT counts: a LOCAL object (count without FMN_SHARED) is reachable from one domain only, and a domain runs on one
 * thread at a time. A domain is the app's (0: the loop thread's update, managers, ports and Elm processes) or one Concurrent process
 * with the Elm processes it starts (its record's id). Values leave a domain only through the crossing walk (fmn_mt_cross.h), which
 * moves a node of count 1 to the receiving domain and marks everything else shared.
 *
 * With FMN_CHECK the invariant is checked: a registry records the domain of every local object, set at fmn_alloc to the domain that
 * runs, moved to the receiver by the crossing walk (fmn_cross_to) and to the reclaiming domain by the exclusive rule; every dup and drop
 * of a local object compares it with the domain that runs and counts a fault when they differ (the first ones are printed). The domain
 * that runs is a thread local stack: the scheduler pushes the domain of a process around its step and of a timer's process around its
 * work (Firmiana.Mono.MtSched), and fmn_conc.h pushes the receiving domain around a delivery (the work that T1c-3 posts to the receiver's
 * worker). Teardown runs as "any domain" (unchecked: on the loop thread, after every domain has stopped). fmn_shutdown prints
 * `FMN_CHECK owner: checks N faults F`; F must be 0. The registry is one table under a short lock; the counters are atomic (T1c-3: workers).
 * -DFMN_MT_OWN_SELFTEST (with FMN_CHECK) leaves the deliveries in the sender's domain: the check must then find faults (t1c2/run.py). */
#ifdef FMN_CHECK
#define FMN_MT_DOM_ANY      0xFFFFFFFFu   /* unchecked: teardown, and objects made while it runs */
static FMN_TLS uint32_t fmn_mt_dom;                                 /* the domain that runs (0: the app's) */
static FMN_TLS uint32_t fmn_mt_dom_stack[256]; static FMN_TLS unsigned fmn_mt_dom_depth;
static FMN_TLS uint32_t fmn_mt_xdom;                                /* the receiver of the crossing walk that runs */
typedef struct { uintptr_t p; uint32_t d; } fmn_mt_own_e;
static fmn_mt_own_e *fmn_mt_own_tab; static size_t fmn_mt_own_cap, fmn_mt_own_n;
static size_t fmn_mt_own_checks, fmn_mt_own_faults;
static char fmn_mt_own_lock;
static size_t fmn_mt_own_hash(uintptr_t p) { uint64_t q = (uint64_t)(p >> 3) * 0x9E3779B97F4A7C15ull; return (size_t)(q >> 20); }
static void fmn_mt_own_put(uintptr_t p, uint32_t d) {               /* under the lock; the table has room */
  size_t h = fmn_mt_own_hash(p) & (fmn_mt_own_cap - 1);
  while (fmn_mt_own_tab[h].p != 0 && fmn_mt_own_tab[h].p != p) h = (h + 1) & (fmn_mt_own_cap - 1);
  if (fmn_mt_own_tab[h].p == 0) fmn_mt_own_n++;
  fmn_mt_own_tab[h].p = p; fmn_mt_own_tab[h].d = d;
}
/* the domain of an object from now on (an entry is never removed: a dead object's is FMN_MT_DOM_ANY, and every allocation sets its own) */
static void fmn_mt_own_set(const void *o, uint32_t d) {
  FMN_MT_LOCK(fmn_mt_own_lock);
  if ((fmn_mt_own_n + 1) * 2 > fmn_mt_own_cap) {
    fmn_mt_own_e *old = fmn_mt_own_tab; size_t oc = fmn_mt_own_cap, i;
    fmn_mt_own_cap = oc == 0 ? 4096 : oc * 2;
    fmn_mt_own_tab = (fmn_mt_own_e *)calloc(fmn_mt_own_cap, sizeof(fmn_mt_own_e));
    if (fmn_mt_own_tab == NULL) fmn_oom();
    fmn_mt_own_n = 0;
    for (i = 0; i < oc; i++) if (old[i].p != 0) fmn_mt_own_put(old[i].p, old[i].d);
    free(old);
  }
  fmn_mt_own_put((uintptr_t)o, d);
  FMN_MT_UNLOCK(fmn_mt_own_lock);
}
static uint32_t fmn_mt_own_get(const void *o) {
  uint32_t d = FMN_MT_DOM_ANY;
  FMN_MT_LOCK(fmn_mt_own_lock);
  if (fmn_mt_own_cap != 0) {
    size_t h = fmn_mt_own_hash((uintptr_t)o) & (fmn_mt_own_cap - 1);
    while (fmn_mt_own_tab[h].p != 0) { if (fmn_mt_own_tab[h].p == (uintptr_t)o) { d = fmn_mt_own_tab[h].d; break; } h = (h + 1) & (fmn_mt_own_cap - 1); }
  }
  FMN_MT_UNLOCK(fmn_mt_own_lock);
  return d;
}
static void fmn_mt_own_check1(const fmn_hdr *o, const char *what) {
  uint32_t d = fmn_mt_own_get(o);
  __atomic_add_fetch(&fmn_mt_own_checks, 1, __ATOMIC_RELAXED);      /* T1c-3: from every thread */
  if (d == FMN_MT_DOM_ANY || d == fmn_mt_dom) return;
  if (__atomic_add_fetch(&fmn_mt_own_faults, 1, __ATOMIC_RELAXED) <= 8)
    fprintf(stderr, "FMN_CHECK owner fault: %s of a local object (tag 0x%x, count %u) of domain %u in domain %u\n",
            what, (unsigned)o->tag, (unsigned)o->rc, (unsigned)d, (unsigned)fmn_mt_dom);
}
static void fmn_mt_dom_push(uint32_t d) {
  if (fmn_mt_dom_depth == 256) { fprintf(stderr, "FMN_CHECK: domain stack overflow\n"); abort(); }
  fmn_mt_dom_stack[fmn_mt_dom_depth++] = fmn_mt_dom; fmn_mt_dom = d;
}
static void fmn_mt_dom_pop(void) {
  if (fmn_mt_dom_depth == 0) { fprintf(stderr, "FMN_CHECK: domain stack underflow\n"); abort(); }
  fmn_mt_dom = fmn_mt_dom_stack[--fmn_mt_dom_depth];
}
/* at fmn_shutdown: the result, and the table back to the system */
static void fmn_mt_owner_report(void) {
  fprintf(stderr, "FMN_CHECK owner: checks %zu faults %zu\n", fmn_mt_own_checks, fmn_mt_own_faults);
  free(fmn_mt_own_tab); fmn_mt_own_tab = NULL; fmn_mt_own_cap = fmn_mt_own_n = 0;
}
#define FMN_MT_OWN_BORN(o)        fmn_mt_own_set((o), fmn_mt_dom)
#define FMN_MT_OWN_DEAD(o)        fmn_mt_own_set((o), FMN_MT_DOM_ANY)
#define FMN_MT_OWN_TAKE(o)        fmn_mt_own_set((o), fmn_mt_dom)        /* the exclusive rule: the reclaiming domain owns it now */
#define FMN_MT_OWN_MOVED(o)       fmn_mt_own_set((o), fmn_mt_xdom)       /* the crossing walk: the receiver owns it now */
#define FMN_MT_OWN_REALLOC(p, q)  do { fmn_mt_own_set((q), fmn_mt_own_get(p)); if ((void *)(p) != (void *)(q)) fmn_mt_own_set((p), FMN_MT_DOM_ANY); } while (0)
#define FMN_MT_OWN_CHECK(o, what) do { if (fmn_mt_dom != FMN_MT_DOM_ANY) fmn_mt_own_check1((o), (what)); } while (0)
#define FMN_MT_XDOM(d)            (fmn_mt_xdom = (d))
#define FMN_MT_DOM_OF(o)          fmn_mt_own_get(o)
#ifndef FMN_MT_OWN_SELFTEST
#define FMN_MT_DOM_PUSH(d)        fmn_mt_dom_push(d)
#else
#define FMN_MT_DOM_PUSH(d)        fmn_mt_dom_push(fmn_mt_dom)   /* the check's own test: deliveries stay in the sender's domain (faults) */
#endif
#define FMN_MT_DOM_PUSH_OF(o)     fmn_mt_dom_push(fmn_mt_own_get(o))
#define FMN_MT_DOM_POP()          fmn_mt_dom_pop()
#define FMN_MT_DOM_ALL()          (fmn_mt_dom = FMN_MT_DOM_ANY)
#define FMN_MT_OWNER_REPORT()     fmn_mt_owner_report()
#else
#define FMN_MT_OWN_BORN(o)        ((void)0)
#define FMN_MT_OWN_DEAD(o)        ((void)0)
#define FMN_MT_OWN_TAKE(o)        ((void)0)
#define FMN_MT_OWN_MOVED(o)       ((void)0)
#define FMN_MT_OWN_REALLOC(p, q)  ((void)0)
#define FMN_MT_OWN_CHECK(o, what) ((void)0)
#define FMN_MT_XDOM(d)            ((void)0)
#define FMN_MT_DOM_OF(o)          0u
#define FMN_MT_DOM_PUSH(d)        ((void)0)
#define FMN_MT_DOM_PUSH_OF(o)     ((void)0)
#define FMN_MT_DOM_POP()          ((void)0)
#define FMN_MT_DOM_ALL()          ((void)0)
#define FMN_MT_OWNER_REPORT()     ((void)0)
#endif
