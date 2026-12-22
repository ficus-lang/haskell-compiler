/* fic_mt_cross.h -- T1c-m (docs/T1C-REFRESH.md section 3, T1-D8): the crossing walk, and the deep copy it is measured against; T1c-1:
 * the crossed mark of a cell, sticky globals. Needs fic_rt.h built with FIC_MT (fic_mt_base.h). T1c-2: fic_conc.h calls the walk at
 * every T1a crossing (fic_cross_to: send, the arguments of a spawn; fic_mt_share: an exit value, a Lazy value) and the first spawn
 * makes the globals sticky (fic_mt_stick_globals).
 *
 * fic_cross(root): the sender gives up its reference to root (send consumes the message). The walk goes down from the root with
 * the layout of the generic drop (nptr words, PAP mask, vector descriptor; raw vectors and strings that own their text are leaves, a view has its parent, STR-3):
 *   - a node with count 1 is reachable only through its crossing parent: it is MOVED (stays local, the receiver owns it); the walk
 *     goes on into its children, which may be held elsewhere;
 *   - a node with a count above 1 is also held by the sender: it and everything below it are MARKED SHARED (bit 31), stopping at
 *     nodes already flagged (shared or sticky).
 * No allocation but the walk's own stack; a resend of shared data is O(1). A moved or marked cell of a pool class gets
 * FIC_CLS_CROSSED: it may now die on another thread, so its free tests the owner of its slab (fic_mt_free.h).
 * fic_deep_copy(root): Erlang's rule, a fresh local tree (a DAG is copied as a tree), the root borrowed. Pooled objects (up to 256
 * bytes), strings and vectors; anything else aborts (measurement only).
 * Lazy cells (fic_lazy.h) are walked as plain nodes: moved with their thunk or value, or marked shared with them; the force of a shared
 * cell is a CAS (fic_mt_lazy.h, T1c-2) that marks the value it stores shared.
 * T1c-2: with FIC_CHECK a moved node is recorded as the receiver's (fic_cross_to; fic_mt_owner.h).
 * T1c-1 review S3: the records of fic_conc.h (a process or channel, FIC_TAG_CPROC, and a router, FIC_TAG_CONC_ROUTER) are mutable and
 * belong to their owner's domain: a message that names one marks the record itself shared (so its count is atomic, and the registry,
 * its last holder, reclaims it by the exclusive rule: fic_conc_sweep) and never walks below it (mailbox, process, awaiters stay local).
 * T1c-3 review M1: so does an Elm process (fic_sched.h's fic_proc, the value of a Process.Id): its thread writes its root, stack and
 * mailbox, so the walk marks the process itself shared, whatever its count, and never walks below it; a process that ends gives up
 * what it holds on its own thread (fic_mt_proc_done), so its last holder, on any thread, finds nothing below it.
 * Since T1c-1 review 1 this file is part of every MT program (fic_rt.h includes it before fic_mt_end.h): its functions are FIC_UNUSED. */
#ifndef FIC_MT_CROSS_H
#define FIC_MT_CROSS_H

#if !defined(FIC_MT)
#  error "fic_mt_cross.h needs FIC_MT"
#endif

#define FIC_MT_TAG_LAZY     0xFFF2u      /* fic_lazy.h's FIC_TAG_LAZY (asserted there in MT mode) */
#define FIC_MT_TAG_CPROC    0xFFB0u      /* fic_conc.h's FIC_TAG_CPROC and FIC_TAG_CONC_ROUTER (asserted there in MT mode) */
#define FIC_MT_TAG_ROUTER   0xFFB1u
#define FIC_MT_TAG_PROC     0xFFC6u      /* fic_sched.h's FIC_TAG_PROC (asserted in fic_mt_work.h) */
#define FIC_MT_RECORD(o)    ((o)->tag == FIC_MT_TAG_CPROC || (o)->tag == FIC_MT_TAG_ROUTER || (o)->tag == FIC_MT_TAG_PROC)

static FIC_TLS fic_ref *fic_xstack; static FIC_TLS size_t fic_xtop, fic_xcap;
static FIC_UNUSED void fic_xpush(fic_ref o) {
  if (fic_xtop == fic_xcap) {
    size_t cap = fic_xcap == 0 ? 1024 : fic_xcap * 2;
    fic_ref *s = (fic_ref *)realloc(fic_xstack, cap * sizeof(fic_ref));
    if (s == NULL) abort();
    fic_xstack = s; fic_xcap = cap;
  }
  fic_xstack[fic_xtop++] = o;
}
/* the walk's stack back to the system when no walk is running (after the one-time walks of the globals; a thread's end) */
static FIC_UNUSED void fic_xstack_release(void) {
  if (fic_xtop == 0) { free(fic_xstack); fic_xstack = NULL; fic_xcap = 0; }
}

/* every reference word of o, as the generic drop finds them */
#define FIC_FOR_KIDS(o, K) do { \
    switch ((o)->tag) { \
    case FIC_TAG_VEC_REF: { fic_vec *v_ = FIC_VEC(o); int64_t i_; \
      for (i_ = 0; i_ < v_->len; i_++) { fic_ref *s_ = (fic_ref *)(void *)(v_->data + (size_t)i_ * v_->esize); K; } break; } \
    case FIC_TAG_VEC_RAW: break; \
    case FIC_TAG_STRING: if ((o)->nptr != 0) { fic_ref *s_ = &FIC_STRVIEW(o)->parent; K; } break; \
    case FIC_TAG_VECTOR: { fic_vector *v_ = FIC_VECTOR(o); const fic_vdesc *d_ = v_->desc; \
      if (d_ != NULL) { int64_t i_; uint32_t j_; for (i_ = 0; i_ < v_->len; i_++) for (j_ = 0; j_ < d_->nref; j_++) { \
        fic_ref *s_ = (fic_ref *)(void *)(v_->data + (size_t)i_ * v_->esize + d_->off[j_]); K; } } break; } \
    case FIC_TAG_PAP: { fic_pap *p_ = (fic_pap *)(o); uint32_t i_; { fic_ref *s_ = &p_->fun; K; } \
      for (i_ = 0; i_ < p_->nargs; i_++) { if ((p_->mask >> i_) & 1u) { fic_ref *s_ = &p_->args[i_].p; K; } } break; } \
    default: { char *kid_ = (char *)((o) + 1); unsigned i_; size_t st_ = FIC_KID_STRIDE(o); \
      if ((o)->tag == FIC_TAG_CLOSURE) kid_ += sizeof(void *); \
      for (i_ = 0; i_ < (o)->nptr; i_++) { fic_ref *s_ = (fic_ref *)(void *)(kid_ + i_ * st_); K; } break; } \
    } \
  } while (0)

/* counters of the last walk (for the measurement) */
static FIC_TLS size_t fic_x_moved, fic_x_marked;

/* the cell may die on another thread from now on (pool classes only: huge and malloc'd blocks are freed the same way by any thread) */
#define FIC_MT_CROSSED(o) do { if ((unsigned)(o)->cls - 2u <= FIC_MAX_CLASS - 2u) (o)->cls |= FIC_CLS_CROSSED; } while (0)

/* o and everything below it that is local becomes shared (stopping at flagged nodes, at the records of fic_conc.h and at Elm processes) */
static FIC_UNUSED void fic_mt_mark(fic_ref o) {
  size_t mb = fic_xtop;
  fic_xpush(o);
  while (fic_xtop > mb) {
    fic_ref m = fic_xstack[--fic_xtop];
    if ((int32_t)m->rc < 0) continue;
    m->rc |= FIC_SHARED; fic_x_marked++; FIC_MT_CROSSED(m);
    if (FIC_MT_RECORD(m)) continue;                         /* S3, M1: not below a record or a process */
    FIC_FOR_KIDS(m, if ((int32_t)FIC_RC_READ(*s_) >= 0) fic_xpush(*s_));
  }
}

static FIC_UNUSED void fic_cross(fic_ref root) {
  size_t base = fic_xtop;
  fic_x_moved = fic_x_marked = 0;
  fic_xpush(root);
  while (fic_xtop > base) {
    fic_ref o = fic_xstack[--fic_xtop];
    uint32_t r = FIC_RC_READ(o);
    if ((int32_t)r < 0) continue;                         /* shared already, or sticky */
    if (FIC_MT_RECORD(o)) { o->rc = r | FIC_SHARED; fic_x_marked++; FIC_MT_CROSSED(o); continue; }   /* S3: shared, not below */
    if (r == 1) { fic_x_moved++; FIC_MT_CROSSED(o); FIC_MT_OWN_MOVED(o); FIC_FOR_KIDS(o, fic_xpush(*s_)); continue; }
    /* held by the sender too: mark it and everything below it (the receiver's count is the one the sender gave up) */
    fic_mt_mark(o);
  }
}
/* T1c-2: the walk of a crossing to the domain `to` (FIC_CHECK records the moved nodes as its own; otherwise the same as fic_cross) */
static FIC_UNUSED void fic_cross_to(fic_ref root, uint32_t to) {
  (void)to;
  FIC_MT_XDOM(to);
  fic_cross(root);
}
/* T1c-2: a value that more than one domain may hold from now on (an exit value in its process's record, a Lazy value in a shared cell):
   it and everything below it are marked shared, whatever their counts (the holder's count is kept, now atomic) */
static FIC_UNUSED void fic_mt_share(fic_ref root) {
  fic_x_moved = fic_x_marked = 0;
  fic_mt_mark(root);
}

/* Sticky globals (T1-D9; T1c-1 review S1). After the LAST global is initialized and before the first spawn, on the one thread that
   runs then, the values of all the globals are made sticky in one call, fic_mt_stick(roots, n) (fic_mt_stick_globals): every local node below a
   root gets FIC_SHARED | FIC_STICKY over its count, which then never changes, so eight workers reading a global move no cache line.
   The walk stops at flagged nodes (statics, sticky or shared already).
   A Lazy cell is not made sticky: its force writes it and gives up its thunk, and a sticky count cannot follow that. It is marked
   shared (its count stays exact and atomic), and so is everything below it that is local (T1c-2: its thunk may be called, or its value
   read, by any domain; a shared object never points to a local one); the force of a shared cell is the CAS of fic_mt_lazy.h.
   Counts taken and given up while a node is sticky are not counted, so the count of the moment of fic_mt_stick says nothing at the end
   (a thunk that dies gives up its count on a sticky node without effect; a global made after another holds part of it uncounted).
   The end is therefore not a "count back" but a sweep, fic_mt_unstick(roots, n), called with every root at once, after ALL teardown
   (every domain, the model, every queue: nothing but the globals may hold a node made sticky): each sticky node reachable from a root is
   freed exactly once, whatever its count; each reference from a sticky node (or a root) to a node that is not sticky (a Lazy cell, a
   value made later) is dropped as a count. Statics (FIC_IMMORTAL exactly, no count below) are left alone. `live 0` holds as in ST. */
static FIC_UNUSED void fic_mt_stick(fic_ref const *roots, size_t n) {
  size_t base = fic_xtop, i;
  for (i = 0; i < n; i++) if (roots[i] != NULL) fic_xpush(roots[i]);
  while (fic_xtop > base) {
    fic_ref o = fic_xstack[--fic_xtop];
    if ((int32_t)o->rc < 0) continue;
    if (o->tag == FIC_MT_TAG_LAZY) { fic_mt_mark(o); continue; }       /* shared with what is below it, not sticky (T1c-2) */
    o->rc |= FIC_IMMORTAL;
    FIC_FOR_KIDS(o, if ((int32_t)(*s_)->rc >= 0) fic_xpush(*s_));
  }
  fic_xstack_release();
}
/* The globals of an MT program: fic_init records their reference paths (fic_mt_globals); fic_mt_stick_globals makes them sticky,
   once. It costs a walk over every node below the globals (47 instructions a node, 0.47 G for a global list of 10^7 Ints), so it
   is not done at fic_init: T1c-2 calls it at the first spawn, on the one thread that runs then, and a program that never spawns does
   not pay it. -DFIC_MT_STICK_EARLY sticks at fic_init (the tests: every MT example then runs with sticky globals and the sweep).
   fic_mt_unstick at the end is right in both cases (a root that is not sticky is dropped as a count). */
static fic_ref const *fic_mt_groots; static size_t fic_mt_ngroots; static int fic_mt_gstuck;
static FIC_UNUSED void fic_mt_globals(fic_ref const *roots, size_t n) {
  fic_mt_groots = roots; fic_mt_ngroots = n;
#ifdef FIC_MT_STICK_EARLY
  fic_mt_gstuck = 1; fic_mt_stick(roots, n);
#endif
}
static FIC_UNUSED void fic_mt_stick_globals(void) {
  if (!fic_mt_gstuck) { fic_mt_gstuck = 1; fic_mt_stick(fic_mt_groots, fic_mt_ngroots); }
}
/* a sticky node with a count below the flags (not a static, not one already taken by the sweep, which sets FIC_IMMORTAL exactly) */
#define FIC_MT_STUCK(o) (((o)->rc & FIC_IMMORTAL) == FIC_IMMORTAL && ((o)->rc & ~FIC_IMMORTAL) != 0)
static fic_ref *fic_mt_sw_nodes, *fic_mt_sw_drops; static size_t fic_mt_sw_nn, fic_mt_sw_nc, fic_mt_sw_dn, fic_mt_sw_dc;
static FIC_UNUSED void fic_mt_sw_add(fic_ref **a, size_t *n, size_t *cap, fic_ref p) {
  if (*n == *cap) {
    size_t nc = *cap == 0 ? 256 : *cap * 2;
    fic_ref *na = (fic_ref *)realloc(*a, nc * sizeof(fic_ref));
    if (na == NULL) abort();
    *a = na; *cap = nc;
  }
  (*a)[(*n)++] = p;
}
/* one reference word of a root or a swept node */
static FIC_UNUSED void fic_mt_sw_edge(fic_ref k) {
  if (k == NULL || k->rc == FIC_IMMORTAL) return;                     /* a static, or a sticky node taken already */
  if (FIC_MT_STUCK(k)) { k->rc = FIC_IMMORTAL; fic_mt_sw_add(&fic_mt_sw_nodes, &fic_mt_sw_nn, &fic_mt_sw_nc, k); fic_xpush(k); }
  else fic_mt_sw_add(&fic_mt_sw_drops, &fic_mt_sw_dn, &fic_mt_sw_dc, k);  /* a count of a node that is not sticky */
}
static FIC_UNUSED void fic_mt_unstick(fic_ref const *roots, size_t n) {
  size_t base = fic_xtop, i;
  for (i = 0; i < n; i++) fic_mt_sw_edge(roots[i]);
  while (fic_xtop > base) {
    fic_ref o = fic_xstack[--fic_xtop];
    FIC_FOR_KIDS(o, fic_mt_sw_edge(*s_));
  }
  /* the swept nodes still read as sticky (FIC_IMMORTAL): the drops below leave them alone; then their memory goes back */
  for (i = 0; i < fic_mt_sw_dn; i++) fic_drop(fic_mt_sw_drops[i]);
  for (i = 0; i < fic_mt_sw_nn; i++) fic_free_obj(fic_mt_sw_nodes[i]);
  free(fic_mt_sw_nodes); free(fic_mt_sw_drops);
  fic_mt_sw_nodes = fic_mt_sw_drops = NULL; fic_mt_sw_nn = fic_mt_sw_nc = fic_mt_sw_dn = fic_mt_sw_dc = 0;
  fic_xstack_release();
}
#undef FIC_MT_STUCK

/* the byte size of an object, for the copy */
static FIC_UNUSED size_t fic_obj_bytes(fic_ref o) {
  if (o->tag == FIC_TAG_STRING) return o->nptr != 0 ? sizeof(fic_strview) : sizeof(fic_string) + (size_t)FIC_STR(o)->len + 1;
  if (o->tag == FIC_TAG_VECTOR) return FIC_VECTOR_BYTES(FIC_VECTOR(o)->len, FIC_VECTOR(o)->esize);      /* H22-8: data padded */
  if (o->tag == FIC_TAG_VEC_REF || o->tag == FIC_TAG_VEC_RAW) return sizeof(fic_vec) + (size_t)FIC_VEC(o)->len * FIC_VEC(o)->esize;
  if ((o->cls & ~FIC_CLS_CROSSED) >= 2) return (size_t)(o->cls & ~FIC_CLS_CROSSED) * 8;
  fprintf(stderr, "fic_deep_copy: object of tag %u has no known size\n", (unsigned)o->tag); abort();
}

static FIC_TLS fic_ref **fic_cslot; static FIC_TLS size_t fic_ctop, fic_ccap;

/* one object copied; the slots of its references (still the originals' children) go on the copy stack */
#define FIC_CPUSH(s) do { if (fic_ctop == fic_ccap) { fic_ccap = fic_ccap ? fic_ccap * 2 : 1024; \
      fic_cslot = (fic_ref **)realloc(fic_cslot, fic_ccap * sizeof *fic_cslot); if (!fic_cslot) abort(); } fic_cslot[fic_ctop++] = (s); } while (0)
static FIC_UNUSED fic_ref fic_copy_one(fic_ref o) {
  size_t n;
  fic_ref c;
  if (FIC_IS_STICKY(o)) return o;                                    /* a static or a sticky global: shared by everyone */
  if (o->tag == FIC_TAG_STRING) {                                    /* STR-3: a string that owns its text, also for a view; the pointer is the copy's own */
    int64_t len = FIC_STR(o)->len;
    c = (fic_ref)fic_alloc(sizeof(fic_string) + (size_t)len + 1, FIC_TAG_STRING, 0);
    FIC_STR(c)->len = len; FIC_STR(c)->units = FIC_STR(o)->units; FIC_STR(c)->data = FIC_STR(c)->bytes;
    memcpy(FIC_STR(c)->bytes, FIC_STR(o)->data, (size_t)len + 1);
    return c;
  }
  n = fic_obj_bytes(o);
  c = (fic_ref)fic_alloc(n, o->tag, o->nptr);
  { uint8_t cls = c->cls; memcpy(c, o, n); c->cls = cls; c->rc = 1; }
  if (o->tag == FIC_TAG_VECTOR) FIC_VECTOR(c)->cap = FIC_VECTOR(c)->len;
  if (o->tag == FIC_TAG_VEC_REF || o->tag == FIC_TAG_VEC_RAW) FIC_VEC(c)->cap = FIC_VEC(c)->len;
  if (c != o) FIC_FOR_KIDS(c, FIC_CPUSH(s_));
  return c;
}
/* a fresh copy of root with its own copies of every child (sticky statics are kept); root borrowed */
static FIC_UNUSED fic_ref fic_deep_copy(fic_ref root) {
  size_t base = fic_ctop;
  fic_ref res = fic_copy_one(root);
  while (fic_ctop > base) { fic_ref *slot = fic_cslot[--fic_ctop]; *slot = fic_copy_one(*slot); }
  return res;
}
#undef FIC_CPUSH

#endif
