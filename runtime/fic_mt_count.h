/* fic_mt_count.h -- T1c-1: the counts of the MT runtime (fic_rt.h includes it in place of the ST fic_dup, fic_drop and fic_drop_shared;
 * see fic_mt_base.h). Signed tests (T1-D9): a count with bit 31 clear is local and plain; a flagged one is shared (atomic) or sticky
 * (never changes; a shared count never reaches FIC_STICKY, 2^30 holders). */
static void fic_drop_flagged(fic_ref p);
static void fic_dup_flagged(fic_ref p) {
  if ((FIC_RC_READ(p) & FIC_STICKY) == 0) __atomic_fetch_add(&p->rc, 1u, __ATOMIC_RELAXED);
}
static inline fic_ref fic_dup(fic_ref p) {
  uint32_t r = FIC_RC_READ(p);
  FIC_STAT(fic_n_dup++);
#ifdef FIC_CHECK
  if ((int32_t)r >= 0 && r >= 0x7F000000u) { fprintf(stderr, "FIC_CHECK: reference count overflow\n"); abort(); }
#endif
  if ((int32_t)r >= 0) p->rc = r + 1;
  else fic_dup_flagged(p);
  return p;
}
/* give up one reference: frees the object (and what only it holds) when it was the last */
static inline void fic_drop(fic_ref p) {
  uint32_t r = FIC_RC_READ(p);
  FIC_STAT(fic_n_drop++);
  if ((int32_t)r > 1) p->rc = r - 1;
  else if (r == 1) fic_free_slow(p);
  else fic_drop_flagged(p);
}
/* n more references to p at once (Array.repeat of a reference) */
static inline void fic_rc_add(fic_ref p, uint32_t n) {
  uint32_t r = FIC_RC_READ(p);
  if ((int32_t)r >= 0) p->rc = r + n;
  else if ((r & FIC_STICKY) == 0) __atomic_fetch_add(&p->rc, n, __ATOMIC_RELAXED);
}
/* one reference less to an object that keeps others (its count is above 1, so it cannot die here) */
static inline void fic_rc_lose(fic_ref p) {
  uint32_t r = FIC_RC_READ(p);
  if ((int32_t)r >= 0) p->rc = r - 1;
  else if ((r & FIC_STICKY) == 0) __atomic_fetch_sub(&p->rc, 1u, __ATOMIC_RELEASE);
}
/* a shared object (count above 1) loses one count: it cannot die (drop specialization, S4) */
static inline void fic_drop_shared(fic_ref p) { FIC_STAT(fic_n_drop++); fic_rc_lose(p); }
/* the exclusive rule (T1-D10): a flagged object with one holder (this one) becomes local again; 1 when it did. Out of line (cold). */
static FIC_COLD int fic_excl_reclaim(fic_ref p) {
  if ((int32_t)FIC_RC_READ(p) >= 0) return 0;
  if (__atomic_load_n(&p->rc, __ATOMIC_ACQUIRE) != (FIC_SHARED | 1u)) return 0;
  p->rc = 1;
  return 1;
}
/* the uniqueness test of an in place update with the exclusive rule (the reclaim runs only when the count is not 1) */
#define FIC_RC_EXCL(p)      (FIC_RC_READ(p) == 1 || fic_excl_reclaim(p))
