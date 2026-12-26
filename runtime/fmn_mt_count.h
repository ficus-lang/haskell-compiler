/* fmn_mt_count.h -- T1c-1: the counts of the MT runtime (fmn_rt.h includes it in place of the ST fmn_dup, fmn_drop and fmn_drop_shared;
 * see fmn_mt_base.h). Signed tests (T1-D9): a count with bit 31 clear is local and plain; a flagged one is shared (atomic) or sticky
 * (never changes; a shared count never reaches FMN_STICKY, 2^30 holders). */
static void fmn_drop_flagged(fmn_ref p);
static void fmn_dup_flagged(fmn_ref p) {
  if ((FMN_RC_READ(p) & FMN_STICKY) == 0) __atomic_fetch_add(&p->rc, 1u, __ATOMIC_RELAXED);
}
static inline FMN_ALWAYS_INLINE fmn_ref fmn_dup(fmn_ref p) {
  uint32_t r = FMN_RC_READ(p);
  FMN_STAT(fmn_n_dup++);
#ifdef FMN_CHECK
  if ((int32_t)r >= 0 && r >= 0x7F000000u) { fprintf(stderr, "FMN_CHECK: reference count overflow\n"); abort(); }
#endif
  if ((int32_t)r >= 0) { FMN_MT_OWN_CHECK(p, "dup"); p->rc = r + 1; }      /* T1c-2: FMN_CHECK's owner check (fmn_mt_owner.h) */
  else fmn_dup_flagged(p);
  return p;
}
/* give up one reference: frees the object (and what only it holds) when it was the last */
static inline FMN_ALWAYS_INLINE void fmn_drop(fmn_ref p) {
  uint32_t r = FMN_RC_READ(p);
  FMN_STAT(fmn_n_drop++);
  if ((int32_t)r >= 0) FMN_MT_OWN_CHECK(p, "drop");
  if ((int32_t)r > 1) p->rc = r - 1;
  else if (r == 1) fmn_free_slow(p);
  else fmn_drop_flagged(p);
}
/* n more references to p at once (Array.repeat of a reference) */
static inline void fmn_rc_add(fmn_ref p, uint32_t n) {
  uint32_t r = FMN_RC_READ(p);
  if ((int32_t)r >= 0) { FMN_MT_OWN_CHECK(p, "dup"); p->rc = r + n; }
  else if ((r & FMN_STICKY) == 0) __atomic_fetch_add(&p->rc, n, __ATOMIC_RELAXED);
}
/* one reference less to an object whose count the caller saw as not 1 (it took the children's counts it needs first). A local count
   above 1 cannot die here, as in ST mode. A flagged count is never 1, so `not 1` includes FMN_SHARED | 1: this caller may be the last
   holder, or become it in a race with another holder doing the same, so the flagged branch is a full release (acq_rel, freed when
   it reaches FMN_SHARED; T1c-1 review M1: a fetch_sub alone leaked the object) */
static inline FMN_ALWAYS_INLINE void fmn_rc_lose(fmn_ref p) {
  uint32_t r = FMN_RC_READ(p);
  if ((int32_t)r >= 0) { FMN_MT_OWN_CHECK(p, "drop"); p->rc = r - 1; }
  else fmn_drop_flagged(p);
}
/* the drop of an object whose count the caller saw as not 1 (drop specialization, S4): a local one cannot die; a flagged one may */
static inline FMN_ALWAYS_INLINE void fmn_drop_shared(fmn_ref p) { FMN_STAT(fmn_n_drop++); fmn_rc_lose(p); }
/* the exclusive rule (T1-D10): a flagged object with one holder (this one) becomes local again; 1 when it did. Out of line (cold). */
static FMN_COLD int fmn_excl_reclaim(fmn_ref p) {
  if ((int32_t)FMN_RC_READ(p) >= 0) return 0;
  if (__atomic_load_n(&p->rc, __ATOMIC_ACQUIRE) != (FMN_SHARED | 1u)) return 0;
  p->rc = 1;
  FMN_MT_OWN_TAKE(p);                 /* T1c-2 (FMN_CHECK): local to the domain that reclaims it */
  return 1;
}
/* the uniqueness test of an in place update with the exclusive rule (the reclaim runs only when the count is not 1) */
#define FMN_RC_EXCL(p)      (FMN_RC_READ(p) == 1 || fmn_excl_reclaim(p))
