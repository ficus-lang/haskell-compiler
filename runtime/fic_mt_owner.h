/* fic_mt_owner.h -- T1c-2 (docs/T1C-REFRESH.md section 3 and slice T1c-2): the owner check of the MT runtime. Not a header of its own:
 * fic_rt.h includes it after fic_mt_base.h when FIC_MT is defined. Without FIC_CHECK every macro below is empty (no code, no data).
 *
 * The invariant of the MT counts: a LOCAL object (count without FIC_SHARED) is reachable from one domain only, and a domain runs on one
 * thread at a time. A domain is the app's (0: the loop thread's update, managers, ports and Elm processes) or one Concurrent process
 * with the Elm processes it starts (its record's id). Values leave a domain only through the crossing walk (fic_mt_cross.h), which
 * moves a node of count 1 to the receiving domain and marks everything else shared.
 *
 * With FIC_CHECK the invariant is checked: a registry records the domain of every local object, set at fic_alloc to the domain that
 * runs, moved to the receiver by the crossing walk (fic_cross_to) and to the reclaiming domain by the exclusive rule; every dup and drop
 * of a local object compares it with the domain that runs and counts a fault when they differ (the first ones are printed). The domain
 * that runs is a thread local stack: the scheduler pushes the domain of a process around its step and of a timer's process around its
 * work (Ficus.Mono.MtSched), and fic_conc.h pushes the receiving domain around a delivery (the work that T1c-3 posts to the receiver's
 * worker). Teardown runs as "any domain" (unchecked: on the loop thread, after every domain has stopped). fic_shutdown prints
 * `FIC_CHECK owner: checks N faults F`; F must be 0. The registry is one table under a short lock; the counters are atomic (T1c-3: workers).
 * -DFIC_MT_OWN_SELFTEST (with FIC_CHECK) leaves the deliveries in the sender's domain: the check must then find faults (t1c2/run.py). */
#ifdef FIC_CHECK
#define FIC_MT_DOM_ANY      0xFFFFFFFFu   /* unchecked: teardown, and objects made while it runs */
static FIC_TLS uint32_t fic_mt_dom;                                 /* the domain that runs (0: the app's) */
static FIC_TLS uint32_t fic_mt_dom_stack[256]; static FIC_TLS unsigned fic_mt_dom_depth;
static FIC_TLS uint32_t fic_mt_xdom;                                /* the receiver of the crossing walk that runs */
typedef struct { uintptr_t p; uint32_t d; } fic_mt_own_e;
static fic_mt_own_e *fic_mt_own_tab; static size_t fic_mt_own_cap, fic_mt_own_n;
static size_t fic_mt_own_checks, fic_mt_own_faults;
static char fic_mt_own_lock;
static size_t fic_mt_own_hash(uintptr_t p) { uint64_t q = (uint64_t)(p >> 3) * 0x9E3779B97F4A7C15ull; return (size_t)(q >> 20); }
static void fic_mt_own_put(uintptr_t p, uint32_t d) {               /* under the lock; the table has room */
  size_t h = fic_mt_own_hash(p) & (fic_mt_own_cap - 1);
  while (fic_mt_own_tab[h].p != 0 && fic_mt_own_tab[h].p != p) h = (h + 1) & (fic_mt_own_cap - 1);
  if (fic_mt_own_tab[h].p == 0) fic_mt_own_n++;
  fic_mt_own_tab[h].p = p; fic_mt_own_tab[h].d = d;
}
/* the domain of an object from now on (an entry is never removed: a dead object's is FIC_MT_DOM_ANY, and every allocation sets its own) */
static void fic_mt_own_set(const void *o, uint32_t d) {
  FIC_MT_LOCK(fic_mt_own_lock);
  if ((fic_mt_own_n + 1) * 2 > fic_mt_own_cap) {
    fic_mt_own_e *old = fic_mt_own_tab; size_t oc = fic_mt_own_cap, i;
    fic_mt_own_cap = oc == 0 ? 4096 : oc * 2;
    fic_mt_own_tab = (fic_mt_own_e *)calloc(fic_mt_own_cap, sizeof(fic_mt_own_e));
    if (fic_mt_own_tab == NULL) abort();
    fic_mt_own_n = 0;
    for (i = 0; i < oc; i++) if (old[i].p != 0) fic_mt_own_put(old[i].p, old[i].d);
    free(old);
  }
  fic_mt_own_put((uintptr_t)o, d);
  FIC_MT_UNLOCK(fic_mt_own_lock);
}
static uint32_t fic_mt_own_get(const void *o) {
  uint32_t d = FIC_MT_DOM_ANY;
  FIC_MT_LOCK(fic_mt_own_lock);
  if (fic_mt_own_cap != 0) {
    size_t h = fic_mt_own_hash((uintptr_t)o) & (fic_mt_own_cap - 1);
    while (fic_mt_own_tab[h].p != 0) { if (fic_mt_own_tab[h].p == (uintptr_t)o) { d = fic_mt_own_tab[h].d; break; } h = (h + 1) & (fic_mt_own_cap - 1); }
  }
  FIC_MT_UNLOCK(fic_mt_own_lock);
  return d;
}
static void fic_mt_own_check1(const fic_hdr *o, const char *what) {
  uint32_t d = fic_mt_own_get(o);
  __atomic_add_fetch(&fic_mt_own_checks, 1, __ATOMIC_RELAXED);      /* T1c-3: from every thread */
  if (d == FIC_MT_DOM_ANY || d == fic_mt_dom) return;
  if (__atomic_add_fetch(&fic_mt_own_faults, 1, __ATOMIC_RELAXED) <= 8)
    fprintf(stderr, "FIC_CHECK owner fault: %s of a local object (tag 0x%x, count %u) of domain %u in domain %u\n",
            what, (unsigned)o->tag, (unsigned)o->rc, (unsigned)d, (unsigned)fic_mt_dom);
}
static void fic_mt_dom_push(uint32_t d) {
  if (fic_mt_dom_depth == 256) { fprintf(stderr, "FIC_CHECK: domain stack overflow\n"); abort(); }
  fic_mt_dom_stack[fic_mt_dom_depth++] = fic_mt_dom; fic_mt_dom = d;
}
static void fic_mt_dom_pop(void) {
  if (fic_mt_dom_depth == 0) { fprintf(stderr, "FIC_CHECK: domain stack underflow\n"); abort(); }
  fic_mt_dom = fic_mt_dom_stack[--fic_mt_dom_depth];
}
/* at fic_shutdown: the result, and the table back to the system */
static void fic_mt_owner_report(void) {
  fprintf(stderr, "FIC_CHECK owner: checks %zu faults %zu\n", fic_mt_own_checks, fic_mt_own_faults);
  free(fic_mt_own_tab); fic_mt_own_tab = NULL; fic_mt_own_cap = fic_mt_own_n = 0;
}
#define FIC_MT_OWN_BORN(o)        fic_mt_own_set((o), fic_mt_dom)
#define FIC_MT_OWN_DEAD(o)        fic_mt_own_set((o), FIC_MT_DOM_ANY)
#define FIC_MT_OWN_TAKE(o)        fic_mt_own_set((o), fic_mt_dom)        /* the exclusive rule: the reclaiming domain owns it now */
#define FIC_MT_OWN_MOVED(o)       fic_mt_own_set((o), fic_mt_xdom)       /* the crossing walk: the receiver owns it now */
#define FIC_MT_OWN_REALLOC(p, q)  do { fic_mt_own_set((q), fic_mt_own_get(p)); if ((void *)(p) != (void *)(q)) fic_mt_own_set((p), FIC_MT_DOM_ANY); } while (0)
#define FIC_MT_OWN_CHECK(o, what) do { if (fic_mt_dom != FIC_MT_DOM_ANY) fic_mt_own_check1((o), (what)); } while (0)
#define FIC_MT_XDOM(d)            (fic_mt_xdom = (d))
#define FIC_MT_DOM_OF(o)          fic_mt_own_get(o)
#ifndef FIC_MT_OWN_SELFTEST
#define FIC_MT_DOM_PUSH(d)        fic_mt_dom_push(d)
#else
#define FIC_MT_DOM_PUSH(d)        fic_mt_dom_push(fic_mt_dom)   /* the check's own test: deliveries stay in the sender's domain (faults) */
#endif
#define FIC_MT_DOM_PUSH_OF(o)     fic_mt_dom_push(fic_mt_own_get(o))
#define FIC_MT_DOM_POP()          fic_mt_dom_pop()
#define FIC_MT_DOM_ALL()          (fic_mt_dom = FIC_MT_DOM_ANY)
#define FIC_MT_OWNER_REPORT()     fic_mt_owner_report()
#else
#define FIC_MT_OWN_BORN(o)        ((void)0)
#define FIC_MT_OWN_DEAD(o)        ((void)0)
#define FIC_MT_OWN_TAKE(o)        ((void)0)
#define FIC_MT_OWN_MOVED(o)       ((void)0)
#define FIC_MT_OWN_REALLOC(p, q)  ((void)0)
#define FIC_MT_OWN_CHECK(o, what) ((void)0)
#define FIC_MT_XDOM(d)            ((void)0)
#define FIC_MT_DOM_OF(o)          0u
#define FIC_MT_DOM_PUSH(d)        ((void)0)
#define FIC_MT_DOM_PUSH_OF(o)     ((void)0)
#define FIC_MT_DOM_POP()          ((void)0)
#define FIC_MT_DOM_ALL()          ((void)0)
#define FIC_MT_OWNER_REPORT()     ((void)0)
#endif
