/* fic_mt_cross.h -- T1c-m (docs/T1C-REFRESH.md section 3, T1-D8): the crossing walk, and the deep copy it is measured against; T1c-1:
 * the crossed mark of a cell, sticky globals. Needs fic_rt.h built with FIC_MT (fic_mt_base.h). Not emitted into programs yet: T1c-2
 * calls the walk at every T1a crossing and the generator makes the globals sticky.
 *
 * fic_cross(root): the sender gives up its reference to root (send consumes the message). The walk goes down from the root with
 * the layout of the generic drop (nptr words, PAP mask, vector descriptor; strings and raw vectors are leaves):
 *   - a node with count 1 is reachable only through its crossing parent: it is MOVED (stays local, the receiver owns it); the walk
 *     goes on into its children, which may be held elsewhere;
 *   - a node with a count above 1 is also held by the sender: it and everything below it are MARKED SHARED (bit 31), stopping at
 *     nodes already flagged (shared or sticky).
 * No allocation but the walk's own stack; a resend of shared data is O(1). A moved or marked cell of a pool class gets
 * FIC_CLS_CROSSED: it may now die on another thread, so its free tests the owner of its slab (fic_mt_free.h).
 * fic_deep_copy(root): Erlang's rule, a fresh local tree (a DAG is copied as a tree), the root borrowed. Pooled objects (up to 256
 * bytes), strings and vectors; anything else aborts (measurement only).
 * Lazy cells (fic_lazy.h) are not walked yet: T1c-2 (their force becomes a CAS). */
#ifndef FIC_MT_CROSS_H
#define FIC_MT_CROSS_H

#if !defined(FIC_MT)
#  error "fic_mt_cross.h needs FIC_MT"
#endif

static FIC_TLS fic_ref *fic_xstack; static FIC_TLS size_t fic_xtop, fic_xcap;
static void fic_xpush(fic_ref o) {
  if (fic_xtop == fic_xcap) {
    size_t cap = fic_xcap == 0 ? 1024 : fic_xcap * 2;
    fic_ref *s = (fic_ref *)realloc(fic_xstack, cap * sizeof(fic_ref));
    if (s == NULL) abort();
    fic_xstack = s; fic_xcap = cap;
  }
  fic_xstack[fic_xtop++] = o;
}

/* every reference word of o, as the generic drop finds them */
#define FIC_FOR_KIDS(o, K) do { \
    switch ((o)->tag) { \
    case FIC_TAG_VEC_REF: { fic_vec *v_ = FIC_VEC(o); int64_t i_; \
      for (i_ = 0; i_ < v_->len; i_++) { fic_ref *s_ = (fic_ref *)(void *)(v_->data + (size_t)i_ * v_->esize); K; } break; } \
    case FIC_TAG_VEC_RAW: case FIC_TAG_STRING: break; \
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

static void fic_cross(fic_ref root) {
  size_t base = fic_xtop;
  fic_x_moved = fic_x_marked = 0;
  fic_xpush(root);
  while (fic_xtop > base) {
    fic_ref o = fic_xstack[--fic_xtop];
    uint32_t r = FIC_RC_READ(o);
    if ((int32_t)r < 0) continue;                         /* shared already, or sticky */
    if (r == 1) { fic_x_moved++; FIC_MT_CROSSED(o); FIC_FOR_KIDS(o, fic_xpush(*s_)); continue; }
    /* held by the sender too: mark it and everything below it (the receiver's count is the one the sender gave up) */
    { size_t mb = fic_xtop;
      fic_xpush(o);
      while (fic_xtop > mb) {
        fic_ref m = fic_xstack[--fic_xtop];
        if ((int32_t)m->rc < 0) continue;
        m->rc |= FIC_SHARED; fic_x_marked++; FIC_MT_CROSSED(m);
        FIC_FOR_KIDS(m, if ((int32_t)FIC_RC_READ(*s_) >= 0) fic_xpush(*s_));
      } }
  }
}

/* Sticky globals (T1-D9): after its initialization, on the one thread that runs before any other, a global's value is made sticky so
   that eight workers reading it move no cache line: every local node below root gets FIC_SHARED | FIC_STICKY over its count, which
   then never changes (the walk stops at flagged nodes: statics, sticky or shared already). The count stays in the low bits, so
   fic_mt_unstick, at the end on the last thread (every other thread has ended), gives the nodes their local counts back and the drop
   of the globals frees them as in ST mode (`live 0`, no leak). A static object (FIC_IMMORTAL with no count below) is left alone. */
static void fic_mt_stick(fic_ref root) {
  size_t base = fic_xtop;
  fic_xpush(root);
  while (fic_xtop > base) {
    fic_ref o = fic_xstack[--fic_xtop];
    if ((int32_t)o->rc < 0) continue;
    o->rc |= FIC_IMMORTAL;
    FIC_FOR_KIDS(o, if ((int32_t)(*s_)->rc >= 0) fic_xpush(*s_));
  }
}
static void fic_mt_unstick(fic_ref root) {
  size_t base = fic_xtop;
  fic_xpush(root);
  while (fic_xtop > base) {
    fic_ref o = fic_xstack[--fic_xtop];
    if ((o->rc & FIC_IMMORTAL) != FIC_IMMORTAL || (o->rc & ~FIC_IMMORTAL) == 0) continue;     /* local again already, or a static */
    o->rc &= ~FIC_IMMORTAL;
    FIC_FOR_KIDS(o, fic_xpush(*s_));
  }
}

/* the byte size of an object, for the copy */
static size_t fic_obj_bytes(fic_ref o) {
  if (o->tag == FIC_TAG_STRING) return sizeof(fic_hdr) + 16 + (size_t)((const int64_t *)(o + 1))[0] + 1;
  if (o->tag == FIC_TAG_VECTOR) return sizeof(fic_vector) + (size_t)FIC_VECTOR(o)->len * FIC_VECTOR(o)->esize;
  if (o->tag == FIC_TAG_VEC_REF || o->tag == FIC_TAG_VEC_RAW) return sizeof(fic_vec) + (size_t)FIC_VEC(o)->len * FIC_VEC(o)->esize;
  if ((o->cls & ~FIC_CLS_CROSSED) >= 2) return (size_t)(o->cls & ~FIC_CLS_CROSSED) * 8;
  fprintf(stderr, "fic_deep_copy: object of tag %u has no known size\n", (unsigned)o->tag); abort();
}

static FIC_TLS fic_ref **fic_cslot; static FIC_TLS size_t fic_ctop, fic_ccap;

/* one object copied; the slots of its references (still the originals' children) go on the copy stack */
#define FIC_CPUSH(s) do { if (fic_ctop == fic_ccap) { fic_ccap = fic_ccap ? fic_ccap * 2 : 1024; \
      fic_cslot = (fic_ref **)realloc(fic_cslot, fic_ccap * sizeof *fic_cslot); if (!fic_cslot) abort(); } fic_cslot[fic_ctop++] = (s); } while (0)
static fic_ref fic_copy_one(fic_ref o) {
  size_t n;
  fic_ref c;
  if (FIC_IS_STICKY(o)) return o;                                    /* a static or a sticky global: shared by everyone */
  n = fic_obj_bytes(o);
  c = (fic_ref)fic_alloc(n, o->tag, o->nptr);
  { uint8_t cls = c->cls; memcpy(c, o, n); c->cls = cls; c->rc = 1; }
  if (o->tag == FIC_TAG_VECTOR) FIC_VECTOR(c)->cap = FIC_VECTOR(c)->len;
  if (o->tag == FIC_TAG_VEC_REF || o->tag == FIC_TAG_VEC_RAW) FIC_VEC(c)->cap = FIC_VEC(c)->len;
  if (c != o) FIC_FOR_KIDS(c, FIC_CPUSH(s_));
  return c;
}
/* a fresh copy of root with its own copies of every child (sticky statics are kept); root borrowed */
static fic_ref fic_deep_copy(fic_ref root) {
  size_t base = fic_ctop;
  fic_ref res = fic_copy_one(root);
  while (fic_ctop > base) { fic_ref *slot = fic_cslot[--fic_ctop]; *slot = fic_copy_one(*slot); }
  return res;
}
#undef FIC_CPUSH

#endif
