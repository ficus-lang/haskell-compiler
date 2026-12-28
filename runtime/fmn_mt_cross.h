/* fmn_mt_cross.h -- T1c-m (docs/T1C-REFRESH.md section 3, T1-D8): the crossing walk, and the deep copy it is measured against; T1c-1:
 * the crossed mark of a cell, sticky globals. Needs fmn_rt.h built with FMN_MT (fmn_mt_base.h). T1c-2: fmn_conc.h calls the walk at
 * every T1a crossing (fmn_cross_to: send, the arguments of a spawn; fmn_mt_share: an exit value, a Lazy value) and the first spawn
 * makes the globals sticky (fmn_mt_stick_globals).
 *
 * fmn_cross(root): the sender gives up its reference to root (send consumes the message). The walk goes down from the root with
 * the layout of the generic drop (nptr words, PAP mask, vector descriptor; raw vectors and strings that own their text are leaves, a view has its parent, STR-3):
 *   - a node with count 1 is reachable only through its crossing parent: it is MOVED (stays local, the receiver owns it); the walk
 *     goes on into its children, which may be held elsewhere;
 *   - a node with a count above 1 is also held by the sender: it and everything below it are MARKED SHARED (bit 31), stopping at
 *     nodes already flagged (shared or sticky).
 * No allocation but the walk's own stack; a resend of shared data is O(1). A moved or marked cell of a pool class gets
 * FMN_CLS_CROSSED: it may now die on another thread, so its free tests the owner of its slab (fmn_mt_free.h).
 * fmn_deep_copy(root): Erlang's rule, a fresh local tree (a DAG is copied as a tree), the root borrowed. Pooled objects (up to 256
 * bytes), strings and vectors; anything else aborts (measurement only).
 * Lazy cells (fmn_lazy.h) are walked as plain nodes: moved with their thunk or value, or marked shared with them; the force of a shared
 * cell is a CAS (fmn_mt_lazy.h, T1c-2) that marks the value it stores shared.
 * T1c-2: with FMN_CHECK a moved node is recorded as the receiver's (fmn_cross_to; fmn_mt_owner.h).
 * T1c-1 review S3: the records of fmn_conc.h (a process or channel, FMN_TAG_CPROC, and a router, FMN_TAG_CONC_ROUTER) are mutable and
 * belong to their owner's domain: a message that names one marks the record itself shared (so its count is atomic, and the registry,
 * its last holder, reclaims it by the exclusive rule: fmn_conc_sweep) and never walks below it (mailbox, process, awaiters stay local).
 * T1c-3 review M1: so does an Elm process (fmn_sched.h's fmn_proc, the value of a Process.Id): its thread writes its root, stack and
 * mailbox, so the walk marks the process itself shared, whatever its count, and never walks below it; a process that ends gives up
 * what it holds on its own thread (fmn_mt_proc_done), so its last holder, on any thread, finds nothing below it.
 * Since T1c-1 review 1 this file is part of every MT program (fmn_rt.h includes it before fmn_mt_end.h): its functions are FMN_UNUSED. */
#ifndef FMN_MT_CROSS_H
#define FMN_MT_CROSS_H

#if !defined(FMN_MT)
#  error "fmn_mt_cross.h needs FMN_MT"
#endif

#define FMN_MT_TAG_LAZY     0xFFF2u      /* fmn_lazy.h's FMN_TAG_LAZY (asserted there in MT mode) */
#define FMN_MT_TAG_CPROC    0xFFB0u      /* fmn_conc.h's FMN_TAG_CPROC and FMN_TAG_CONC_ROUTER (asserted there in MT mode) */
#define FMN_MT_TAG_ROUTER   0xFFB1u
#define FMN_MT_TAG_PROC     0xFFC6u      /* fmn_sched.h's FMN_TAG_PROC (asserted in fmn_mt_work.h) */
#define FMN_MT_RECORD(o)    ((o)->tag == FMN_MT_TAG_CPROC || (o)->tag == FMN_MT_TAG_ROUTER || (o)->tag == FMN_MT_TAG_PROC)

static FMN_TLS fmn_ref *fmn_xstack; static FMN_TLS size_t fmn_xtop, fmn_xcap;
static FMN_UNUSED void fmn_xpush(fmn_ref o) {
  if (fmn_xtop == fmn_xcap) {
    size_t cap = fmn_xcap == 0 ? 1024 : fmn_xcap * 2;
    fmn_ref *s = (fmn_ref *)realloc(fmn_xstack, cap * sizeof(fmn_ref));
    if (s == NULL) fmn_oom();
    fmn_xstack = s; fmn_xcap = cap;
  }
  fmn_xstack[fmn_xtop++] = o;
}
/* the walk's stack back to the system when no walk is running (after the one-time walks of the globals; a thread's end) */
static FMN_UNUSED void fmn_xstack_release(void) {
  if (fmn_xtop == 0) { free(fmn_xstack); fmn_xstack = NULL; fmn_xcap = 0; }
}

/* every reference word of o, as the generic drop finds them */
#define FMN_FOR_KIDS(o, K) do { \
    switch ((o)->tag) { \
    case FMN_TAG_VEC_REF: { fmn_vec *v_ = FMN_VEC(o); int64_t i_; \
      for (i_ = 0; i_ < v_->len; i_++) { fmn_ref *s_ = (fmn_ref *)(void *)(v_->data + (size_t)i_ * v_->esize); K; } break; } \
    case FMN_TAG_VEC_RAW: break; \
    case FMN_TAG_STRING: if ((o)->nptr != 0) { fmn_ref *s_ = &FMN_STRVIEW(o)->parent; K; } break; \
    case FMN_TAG_VECTOR: { fmn_vector *v_ = FMN_VECTOR(o); const fmn_vdesc *d_ = v_->desc; \
      if (d_ != NULL) { int64_t i_; uint32_t j_; for (i_ = 0; i_ < v_->len; i_++) for (j_ = 0; j_ < d_->nref; j_++) { \
        fmn_ref *s_ = (fmn_ref *)(void *)(v_->data + (size_t)i_ * v_->esize + d_->off[j_]); K; } } break; } \
    case FMN_TAG_PAP: { fmn_pap *p_ = (fmn_pap *)(o); uint32_t i_; { fmn_ref *s_ = &p_->fun; K; } \
      for (i_ = 0; i_ < p_->nargs; i_++) { if ((p_->mask >> i_) & 1u) { fmn_ref *s_ = &p_->args[i_].p; K; } } break; } \
    default: { char *kid_ = (char *)((o) + 1); unsigned i_; size_t st_ = FMN_KID_STRIDE(o); \
      if ((o)->tag == FMN_TAG_CLOSURE) kid_ += sizeof(void *); \
      for (i_ = 0; i_ < (o)->nptr; i_++) { fmn_ref *s_ = (fmn_ref *)(void *)(kid_ + i_ * st_); K; } break; } \
    } \
  } while (0)

/* counters of the last walk (for the measurement) */
static FMN_TLS size_t fmn_x_moved, fmn_x_marked;

/* the cell may die on another thread from now on (pool classes only: huge and malloc'd blocks are freed the same way by any thread) */
#define FMN_MT_CROSSED(o) do { if ((unsigned)(o)->cls - 2u <= FMN_MAX_CLASS - 2u) (o)->cls |= FMN_CLS_CROSSED; } while (0)

/* o and everything below it that is local becomes shared (stopping at flagged nodes, at the records of fmn_conc.h and at Elm processes) */
static FMN_UNUSED void fmn_mt_mark(fmn_ref o) {
  size_t mb = fmn_xtop;
  fmn_xpush(o);
  while (fmn_xtop > mb) {
    fmn_ref m = fmn_xstack[--fmn_xtop];
    if ((int32_t)m->rc < 0) continue;
    m->rc |= FMN_SHARED; fmn_x_marked++; FMN_MT_CROSSED(m);
    if (FMN_MT_RECORD(m)) continue;                         /* S3, M1: not below a record or a process */
    FMN_FOR_KIDS(m, if ((int32_t)FMN_RC_READ(*s_) >= 0) fmn_xpush(*s_));
  }
}

static FMN_UNUSED void fmn_cross(fmn_ref root) {
  size_t base = fmn_xtop;
  fmn_x_moved = fmn_x_marked = 0;
  fmn_xpush(root);
  while (fmn_xtop > base) {
    fmn_ref o = fmn_xstack[--fmn_xtop];
    uint32_t r = FMN_RC_READ(o);
    if ((int32_t)r < 0) continue;                         /* shared already, or sticky */
    if (FMN_MT_RECORD(o)) { o->rc = r | FMN_SHARED; fmn_x_marked++; FMN_MT_CROSSED(o); continue; }   /* S3: shared, not below */
    if (r == 1) { fmn_x_moved++; FMN_MT_CROSSED(o); FMN_MT_OWN_MOVED(o); FMN_FOR_KIDS(o, fmn_xpush(*s_)); continue; }
    /* held by the sender too: mark it and everything below it (the receiver's count is the one the sender gave up) */
    fmn_mt_mark(o);
  }
}
/* T1c-2: the walk of a crossing to the domain `to` (FMN_CHECK records the moved nodes as its own; otherwise the same as fmn_cross) */
static FMN_UNUSED void fmn_cross_to(fmn_ref root, uint32_t to) {
  (void)to;
  FMN_MT_XDOM(to);
  fmn_cross(root);
}
/* T1c-2: a value that more than one domain may hold from now on (an exit value in its process's record, a Lazy value in a shared cell):
   it and everything below it are marked shared, whatever their counts (the holder's count is kept, now atomic) */
static FMN_UNUSED void fmn_mt_share(fmn_ref root) {
  fmn_x_moved = fmn_x_marked = 0;
  fmn_mt_mark(root);
}

/* Sticky globals (T1-D9; T1c-1 review S1). After the LAST global is initialized and before the first spawn, on the one thread that
   runs then, the values of all the globals are made sticky in one call, fmn_mt_stick(roots, n) (fmn_mt_stick_globals): every local node below a
   root gets FMN_SHARED | FMN_STICKY over its count, which then never changes, so eight workers reading a global move no cache line.
   The walk stops at flagged nodes (statics, sticky or shared already).
   A Lazy cell is not made sticky: its force writes it and gives up its thunk, and a sticky count cannot follow that. It is marked
   shared (its count stays exact and atomic), and so is everything below it that is local (T1c-2: its thunk may be called, or its value
   read, by any domain; a shared object never points to a local one); the force of a shared cell is the CAS of fmn_mt_lazy.h.
   Counts taken and given up while a node is sticky are not counted, so the count of the moment of fmn_mt_stick says nothing at the end
   (a thunk that dies gives up its count on a sticky node without effect; a global made after another holds part of it uncounted).
   The end is therefore not a "count back" but a sweep, fmn_mt_unstick(roots, n), called with every root at once, after ALL teardown
   (every domain, the model, every queue: nothing but the globals may hold a node made sticky): each sticky node reachable from a root is
   freed exactly once, whatever its count; each reference from a sticky node (or a root) to a node that is not sticky (a Lazy cell, a
   value made later) is dropped as a count. Statics (FMN_IMMORTAL exactly, no count below) are left alone. `live 0` holds as in ST. */
static FMN_UNUSED void fmn_mt_stick(fmn_ref const *roots, size_t n) {
  size_t base = fmn_xtop, i;
  for (i = 0; i < n; i++) if (roots[i] != NULL) fmn_xpush(roots[i]);
  while (fmn_xtop > base) {
    fmn_ref o = fmn_xstack[--fmn_xtop];
    if ((int32_t)o->rc < 0) continue;
    if (o->tag == FMN_MT_TAG_LAZY) { fmn_mt_mark(o); continue; }       /* shared with what is below it, not sticky (T1c-2) */
    o->rc |= FMN_IMMORTAL;
    FMN_FOR_KIDS(o, if ((int32_t)(*s_)->rc >= 0) fmn_xpush(*s_));
  }
  fmn_xstack_release();
}
/* The globals of an MT program: fmn_init records their reference paths (fmn_mt_globals); fmn_mt_stick_globals makes them sticky,
   once. It costs a walk over every node below the globals (47 instructions a node, 0.47 G for a global list of 10^7 Ints), so it
   is not done at fmn_init: T1c-2 calls it at the first spawn, on the one thread that runs then, and a program that never spawns does
   not pay it. -DFMN_MT_STICK_EARLY sticks at fmn_init (the tests: every MT example then runs with sticky globals and the sweep).
   fmn_mt_unstick at the end is right in both cases (a root that is not sticky is dropped as a count). */
static fmn_ref const *fmn_mt_groots; static size_t fmn_mt_ngroots; static int fmn_mt_gstuck;
static FMN_UNUSED void fmn_mt_globals(fmn_ref const *roots, size_t n) {
  fmn_mt_groots = roots; fmn_mt_ngroots = n;
#ifdef FMN_MT_STICK_EARLY
  fmn_mt_gstuck = 1; fmn_mt_stick(roots, n);
#endif
}
static FMN_UNUSED void fmn_mt_stick_globals(void) {
  if (!fmn_mt_gstuck) { fmn_mt_gstuck = 1; fmn_mt_stick(fmn_mt_groots, fmn_mt_ngroots); }
}
/* a sticky node with a count below the flags (not a static, not one already taken by the sweep, which sets FMN_IMMORTAL exactly) */
#define FMN_MT_STUCK(o) (((o)->rc & FMN_IMMORTAL) == FMN_IMMORTAL && ((o)->rc & ~FMN_IMMORTAL) != 0)
static fmn_ref *fmn_mt_sw_nodes, *fmn_mt_sw_drops; static size_t fmn_mt_sw_nn, fmn_mt_sw_nc, fmn_mt_sw_dn, fmn_mt_sw_dc;
static FMN_UNUSED void fmn_mt_sw_add(fmn_ref **a, size_t *n, size_t *cap, fmn_ref p) {
  if (*n == *cap) {
    size_t nc = *cap == 0 ? 256 : *cap * 2;
    fmn_ref *na = (fmn_ref *)realloc(*a, nc * sizeof(fmn_ref));
    if (na == NULL) fmn_oom();
    *a = na; *cap = nc;
  }
  (*a)[(*n)++] = p;
}
/* one reference word of a root or a swept node */
static FMN_UNUSED void fmn_mt_sw_edge(fmn_ref k) {
  if (k == NULL || k->rc == FMN_IMMORTAL) return;                     /* a static, or a sticky node taken already */
  if (FMN_MT_STUCK(k)) { k->rc = FMN_IMMORTAL; fmn_mt_sw_add(&fmn_mt_sw_nodes, &fmn_mt_sw_nn, &fmn_mt_sw_nc, k); fmn_xpush(k); }
  else fmn_mt_sw_add(&fmn_mt_sw_drops, &fmn_mt_sw_dn, &fmn_mt_sw_dc, k);  /* a count of a node that is not sticky */
}
static FMN_UNUSED void fmn_mt_unstick(fmn_ref const *roots, size_t n) {
  size_t base = fmn_xtop, i;
  for (i = 0; i < n; i++) fmn_mt_sw_edge(roots[i]);
  while (fmn_xtop > base) {
    fmn_ref o = fmn_xstack[--fmn_xtop];
    FMN_FOR_KIDS(o, fmn_mt_sw_edge(*s_));
  }
  /* the swept nodes still read as sticky (FMN_IMMORTAL): the drops below leave them alone; then their memory goes back */
  for (i = 0; i < fmn_mt_sw_dn; i++) fmn_drop(fmn_mt_sw_drops[i]);
  for (i = 0; i < fmn_mt_sw_nn; i++) fmn_free_obj(fmn_mt_sw_nodes[i]);
  free(fmn_mt_sw_nodes); free(fmn_mt_sw_drops);
  fmn_mt_sw_nodes = fmn_mt_sw_drops = NULL; fmn_mt_sw_nn = fmn_mt_sw_nc = fmn_mt_sw_dn = fmn_mt_sw_dc = 0;
  fmn_xstack_release();
}
#undef FMN_MT_STUCK

/* the byte size of an object, for the copy */
static FMN_UNUSED size_t fmn_obj_bytes(fmn_ref o) {
  if (o->tag == FMN_TAG_STRING) return o->nptr != 0 ? sizeof(fmn_strview) : sizeof(fmn_string) + (size_t)FMN_STR(o)->len + 1;
  if (o->tag == FMN_TAG_VECTOR) return FMN_VECTOR_BYTES(FMN_VECTOR(o)->len, FMN_VECTOR(o)->esize);      /* H22-8: data padded */
  if (o->tag == FMN_TAG_VEC_REF || o->tag == FMN_TAG_VEC_RAW) return sizeof(fmn_vec) + (size_t)FMN_VEC(o)->len * FMN_VEC(o)->esize;
  if ((o->cls & ~FMN_CLS_CROSSED) >= 2) return (size_t)(o->cls & ~FMN_CLS_CROSSED) * 8;
  fprintf(stderr, "fmn_deep_copy: object of tag %u has no known size\n", (unsigned)o->tag); abort();
}

static FMN_TLS fmn_ref **fmn_cslot; static FMN_TLS size_t fmn_ctop, fmn_ccap;

/* one object copied; the slots of its references (still the originals' children) go on the copy stack */
#define FMN_CPUSH(s) do { if (fmn_ctop == fmn_ccap) { fmn_ccap = fmn_ccap ? fmn_ccap * 2 : 1024; \
      fmn_cslot = (fmn_ref **)realloc(fmn_cslot, fmn_ccap * sizeof *fmn_cslot); if (!fmn_cslot) fmn_oom(); } fmn_cslot[fmn_ctop++] = (s); } while (0)
static FMN_UNUSED fmn_ref fmn_copy_one(fmn_ref o) {
  size_t n;
  fmn_ref c;
  if (FMN_IS_STICKY(o)) return o;                                    /* a static or a sticky global: shared by everyone */
  if (o->tag == FMN_TAG_STRING) {                                    /* STR-3: a string that owns its text, also for a view; the pointer is the copy's own */
    int64_t len = FMN_STR(o)->len;
    c = (fmn_ref)fmn_alloc(sizeof(fmn_string) + (size_t)len + 1, FMN_TAG_STRING, 0);
    FMN_STR(c)->len = len; FMN_STR(c)->units = FMN_STR(o)->units; FMN_STR(c)->data = FMN_STR(c)->bytes;
    memcpy(FMN_STR(c)->bytes, FMN_STR(o)->data, (size_t)len + 1);
    return c;
  }
  n = fmn_obj_bytes(o);
  c = (fmn_ref)fmn_alloc(n, o->tag, o->nptr);
  { uint8_t cls = c->cls; memcpy(c, o, n); c->cls = cls; c->rc = 1; }
  if (o->tag == FMN_TAG_VECTOR) FMN_VECTOR(c)->cap = FMN_VECTOR(c)->len;
  if (o->tag == FMN_TAG_VEC_REF || o->tag == FMN_TAG_VEC_RAW) FMN_VEC(c)->cap = FMN_VEC(c)->len;
  if (c != o) FMN_FOR_KIDS(c, FMN_CPUSH(s_));
  return c;
}
/* a fresh copy of root with its own copies of every child (sticky statics are kept); root borrowed */
static FMN_UNUSED fmn_ref fmn_deep_copy(fmn_ref root) {
  size_t base = fmn_ctop;
  fmn_ref res = fmn_copy_one(root);
  while (fmn_ctop > base) { fmn_ref *slot = fmn_cslot[--fmn_ctop]; *slot = fmn_copy_one(*slot); }
  return res;
}
#undef FMN_CPUSH

#endif
