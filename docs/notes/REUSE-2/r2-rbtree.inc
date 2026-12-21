/* ===== REUSE-2 hand edit: setBlack, balance1, balance2, ins of bench/morphic rbtree (original nested source) =====
   switches: R2_OWNS  balance1/2 own their scrutinee s (nested cells give tokens); without it they are the compiler's (s borrowed)
             R2_BEST  a token goes to the application with most unchanged fields (else: first in evaluation order)
             R2_SKIP  a non-null token keeps its unchanged fields (and its header when the constructor is the same)
             R2_VOL   pattern loads of reference fields are volatile reads (no 16-byte load)
             R2_ASM   the same with an empty asm barrier                                                      */
typedef fic_o_epiep N;
#define NN(p) ((N *)(p))
#if defined(R2_VOL)
#  define LDR(lv) (*(fic_ref volatile *)&(lv))
#else
#  define LDR(lv) (lv)
#endif
#if defined(R2_ASM)
#  define BAR(x) __asm__("" : "+r"(x))
#else
#  define BAR(x) (void)0
#endif
static inline FIC_ALWAYS_INLINE fic_ref r2_mk(fic_ref tok, uint8_t c, fic_ref l, int64_t k, uint8_t v, fic_ref r) {
  N *o = (N *)fic_reuse(tok, sizeof(N), 1u, 2);
  o->s0 = c; o->r0 = l; o->s1 = k; o->s2 = v; o->r1 = r;
  return (&o->h);
}
#ifdef R2_SKIP
#  define RE(res, tok, upd, full) do { if ((tok) != NULL) { N *o_ = NN(tok); upd; res = (tok); } else { res = full; } } while (0)
#else
#  define RE(res, tok, upd, full) do { res = full; } while (0)
#endif
#define NUL (fic_dup(&fic_nul0))

static fic_ref f55_setBlack(fic_ref v_t) {
  if (v_t->tag == 1u) {
    fic_ref v_l = LDR(NN(v_t)->r0); int64_t v_k = NN(v_t)->s1; uint8_t v_v = NN(v_t)->s2; fic_ref v_r = LDR(NN(v_t)->r1);
    BAR(v_r);
    fic_ref tok = NULL, res;
    if (v_t->rc == 1) tok = v_t; else { fic_dup(v_l); fic_dup(v_r); fic_drop_shared(v_t); }
    RE(res, tok, (o_->s0 = 1), r2_mk(tok, 1, v_l, v_k, v_v, v_r));
    return res;
  }
  return v_t;
}

#ifdef R2_OWNS
/* a matched inner cell: `in` is field of the outer cell `out`; l_, r_ its used reference variables */
#define SPEC2(out, in, l_, r_, other) \
  fic_ref tok0 = NULL, tok1 = NULL; \
  if ((out)->rc == 1) { tok0 = (out); if ((in)->rc == 1) tok1 = (in); else { fic_dup(l_); fic_dup(r_); fic_drop_shared(in); } } \
  else { fic_dup(l_); fic_dup(r_); fic_dup(other); fic_drop_shared(out); }
#define SPEC1(out, l_, r_) \
  fic_ref tok0 = NULL; \
  if ((out)->rc == 1) tok0 = (out); else { fic_dup(l_); fic_dup(r_); fic_drop_shared(out); }

static fic_ref f62_balance1(int64_t v_kv, uint8_t v_vv, fic_ref v_t, fic_ref v_s) {
  N *s = NN(v_s);
  if (v_s->tag == 0u) { fic_drop(v_s); fic_drop(v_t); return NUL; }
  if (s->r0->tag == 1u && NN(s->r0)->s0 == 0) {
    /* Node _ (Node Red l kx vx r1) ky vy r2 -> Node Red (Node Black l kx vx r1) ky vy (Node Black r2 kv vv t) */
    fic_ref c1 = LDR(s->r0); int64_t v_ky = s->s1; uint8_t v_vy = s->s2; fic_ref v_r2 = LDR(s->r1);
    fic_ref v_l = LDR(NN(c1)->r0); int64_t v_kx = NN(c1)->s1; uint8_t v_vx = NN(c1)->s2; fic_ref v_r1 = LDR(NN(c1)->r1);
    BAR(v_r2); BAR(v_r1);
    SPEC2(v_s, c1, v_l, v_r1, v_r2)
    fic_ref a1, a2, res;
#ifdef R2_BEST
    RE(a1, tok1, (o_->s0 = 1), r2_mk(tok1, 1, v_l, v_kx, v_vx, v_r1));
    a2 = r2_mk(NULL, 1, v_r2, v_kv, v_vv, v_t);
    RE(res, tok0, (o_->s0 = 0, o_->r0 = a1, o_->r1 = a2), r2_mk(tok0, 0, a1, v_ky, v_vy, a2));
#else
    a1 = r2_mk(tok0, 1, v_l, v_kx, v_vx, v_r1);
    a2 = r2_mk(tok1, 1, v_r2, v_kv, v_vv, v_t);
    res = r2_mk(NULL, 0, a1, v_ky, v_vy, a2);
#endif
    return res;
  }
  if (s->r1->tag == 1u && NN(s->r1)->s0 == 0) {
    /* Node _ l1 ky vy (Node Red l2 kx vx r) -> Node Red (Node Black l1 ky vy l2) kx vx (Node Black r kv vv t) */
    fic_ref v_l1 = LDR(s->r0); int64_t v_ky = s->s1; uint8_t v_vy = s->s2; fic_ref c2 = LDR(s->r1);
    fic_ref v_l2 = LDR(NN(c2)->r0); int64_t v_kx = NN(c2)->s1; uint8_t v_vx = NN(c2)->s2; fic_ref v_r = LDR(NN(c2)->r1);
    BAR(c2); BAR(v_r);
    SPEC2(v_s, c2, v_l2, v_r, v_l1)
    fic_ref a1, a2, res;
#ifdef R2_BEST
    RE(a1, tok0, (o_->s0 = 1, o_->r1 = v_l2), r2_mk(tok0, 1, v_l1, v_ky, v_vy, v_l2));
    a2 = r2_mk(NULL, 1, v_r, v_kv, v_vv, v_t);
    RE(res, tok1, (o_->r0 = a1, o_->r1 = a2), r2_mk(tok1, 0, a1, v_kx, v_vx, a2));
#else
    a1 = r2_mk(tok0, 1, v_l1, v_ky, v_vy, v_l2);
    a2 = r2_mk(tok1, 1, v_r, v_kv, v_vv, v_t);
    res = r2_mk(NULL, 0, a1, v_kx, v_vx, a2);
#endif
    return res;
  }
  {
    /* Node _ l ky vy r -> Node Black (Node Red l ky vy r) kv vv t */
    fic_ref v_l = LDR(s->r0); int64_t v_ky = s->s1; uint8_t v_vy = s->s2; fic_ref v_r = LDR(s->r1);
    BAR(v_r);
    SPEC1(v_s, v_l, v_r)
    fic_ref a1;
    RE(a1, tok0, (o_->s0 = 0), r2_mk(tok0, 0, v_l, v_ky, v_vy, v_r));
    return r2_mk(NULL, 1, a1, v_kv, v_vv, v_t);
  }
}

static fic_ref f63_balance2(fic_ref v_t, int64_t v_kv, uint8_t v_vv, fic_ref v_s) {
  N *s = NN(v_s);
  if (v_s->tag == 0u) { fic_drop(v_s); fic_drop(v_t); return NUL; }
  if (s->r0->tag == 1u && NN(s->r0)->s0 == 0) {
    /* Node _ (Node Red l kx1 vx1 r1) ky vy r2 -> Node Red (Node Black t kv vv l) kx1 vx1 (Node Black r1 ky vy r2) */
    fic_ref c1 = LDR(s->r0); int64_t v_ky = s->s1; uint8_t v_vy = s->s2; fic_ref v_r2 = LDR(s->r1);
    fic_ref v_l = LDR(NN(c1)->r0); int64_t v_kx1 = NN(c1)->s1; uint8_t v_vx1 = NN(c1)->s2; fic_ref v_r1 = LDR(NN(c1)->r1);
    BAR(v_r2); BAR(v_r1);
    SPEC2(v_s, c1, v_l, v_r1, v_r2)
    fic_ref a1, a2, res;
#ifdef R2_BEST
    a1 = r2_mk(NULL, 1, v_t, v_kv, v_vv, v_l);
    RE(a2, tok0, (o_->s0 = 1, o_->r0 = v_r1), r2_mk(tok0, 1, v_r1, v_ky, v_vy, v_r2));
    RE(res, tok1, (o_->r0 = a1, o_->r1 = a2), r2_mk(tok1, 0, a1, v_kx1, v_vx1, a2));
#else
    a1 = r2_mk(tok0, 1, v_t, v_kv, v_vv, v_l);
    a2 = r2_mk(tok1, 1, v_r1, v_ky, v_vy, v_r2);
    res = r2_mk(NULL, 0, a1, v_kx1, v_vx1, a2);
#endif
    return res;
  }
  if (s->r1->tag == 1u && NN(s->r1)->s0 == 0) {
    /* Node _ l1 ky vy (Node Red l2 kx2 vx2 r2) -> Node Red (Node Black t kv vv l1) ky vy (Node Black l2 kx2 vx2 r2) */
    fic_ref v_l1 = LDR(s->r0); int64_t v_ky = s->s1; uint8_t v_vy = s->s2; fic_ref c2 = LDR(s->r1);
    fic_ref v_l2 = LDR(NN(c2)->r0); int64_t v_kx2 = NN(c2)->s1; uint8_t v_vx2 = NN(c2)->s2; fic_ref v_r2 = LDR(NN(c2)->r1);
    BAR(c2); BAR(v_r2);
    SPEC2(v_s, c2, v_l2, v_r2, v_l1)
    fic_ref a1, a2, res;
#ifdef R2_BEST
    a1 = r2_mk(NULL, 1, v_t, v_kv, v_vv, v_l1);
    RE(a2, tok1, (o_->s0 = 1), r2_mk(tok1, 1, v_l2, v_kx2, v_vx2, v_r2));
    RE(res, tok0, (o_->s0 = 0, o_->r0 = a1, o_->r1 = a2), r2_mk(tok0, 0, a1, v_ky, v_vy, a2));
#else
    a1 = r2_mk(tok0, 1, v_t, v_kv, v_vv, v_l1);
    a2 = r2_mk(tok1, 1, v_l2, v_kx2, v_vx2, v_r2);
    res = r2_mk(NULL, 0, a1, v_ky, v_vy, a2);
#endif
    return res;
  }
  {
    /* Node _ l ky vy r -> Node Black t kv vv (Node Red l ky vy r) */
    fic_ref v_l = LDR(s->r0); int64_t v_ky = s->s1; uint8_t v_vy = s->s2; fic_ref v_r = LDR(s->r1);
    BAR(v_r);
    SPEC1(v_s, v_l, v_r)
    fic_ref a1;
    RE(a1, tok0, (o_->s0 = 0), r2_mk(tok0, 0, v_l, v_ky, v_vy, v_r));
    return r2_mk(NULL, 1, v_t, v_kv, v_vv, a1);
  }
}
#  define BAL1(ky, vy, b, n) return f62_balance1(ky, vy, b, n)
#  define BAL2(a, ky, vy, n) return f63_balance2(a, ky, vy, n)
#else
@@BASE_BALANCE@@
#  define BAL1(ky, vy, b, n) do { fic_ref r_ = f62_balance1(ky, vy, b, n); fic_drop(n); return r_; } while (0)
#  define BAL2(a, ky, vy, n) do { fic_ref r_ = f63_balance2(a, ky, vy, n); fic_drop(n); return r_; } while (0)
#endif

static fic_ref f56_ins(fic_ref v_t, int64_t v_kx, uint8_t v_vx) {
  N *s = NN(v_t);
  if (v_t->tag == 0u) {
    fic_drop(v_t);
    fic_ref l = NUL; fic_ref r = NUL;
    return r2_mk(NULL, 0, l, v_kx, v_vx, r);
  }
  if (s->s0 == 0) {
    /* Node Red a ky vy b */
    fic_ref v_a = LDR(s->r0); int64_t v_ky = s->s1; uint8_t v_vy = s->s2; fic_ref v_b = LDR(s->r1);
    BAR(v_b);
    fic_ref tok = NULL, n, res;
    if (v_t->rc == 1) tok = v_t; else { fic_dup(v_a); fic_dup(v_b); fic_drop_shared(v_t); }
    if (v_kx < v_ky) {
      n = f56_ins(v_a, v_kx, v_vx);
      RE(res, tok, (o_->r0 = n), r2_mk(tok, 0, n, v_ky, v_vy, v_b));
    } else if (v_kx == v_ky) {
      RE(res, tok, (o_->s1 = v_kx, o_->s2 = v_vx), r2_mk(tok, 0, v_a, v_kx, v_vx, v_b));
    } else {
      n = f56_ins(v_b, v_kx, v_vx);
      RE(res, tok, (o_->r1 = n), r2_mk(tok, 0, v_a, v_ky, v_vy, n));
    }
    return res;
  } else {
    /* Node Black a ky vy b */
    fic_ref v_a = LDR(s->r0); int64_t v_ky = s->s1; uint8_t v_vy = s->s2; fic_ref v_b = LDR(s->r1);
    BAR(v_b);
    fic_ref tok = NULL, n, res;
    if (v_t->rc == 1) tok = v_t; else { fic_dup(v_a); fic_dup(v_b); fic_drop_shared(v_t); }
    if (v_kx < v_ky) {
      if (f54_isRed(v_a)) {
        if (tok != NULL) fic_free_obj(tok);
        n = f56_ins(v_a, v_kx, v_vx);
        BAL1(v_ky, v_vy, v_b, n);
      } else {
        n = f56_ins(v_a, v_kx, v_vx);
        RE(res, tok, (o_->r0 = n), r2_mk(tok, 1, n, v_ky, v_vy, v_b));
      }
    } else if (v_kx == v_ky) {
      RE(res, tok, (o_->s1 = v_kx, o_->s2 = v_vx), r2_mk(tok, 1, v_a, v_kx, v_vx, v_b));
    } else {
      if (f54_isRed(v_b)) {
        if (tok != NULL) fic_free_obj(tok);
        n = f56_ins(v_b, v_kx, v_vx);
        BAL2(v_a, v_ky, v_vy, n);
      } else {
        n = f56_ins(v_b, v_kx, v_vx);
        RE(res, tok, (o_->r1 = n), r2_mk(tok, 1, v_a, v_ky, v_vy, n));
      }
    }
    return res;
  }
}
/* ===== end of the REUSE-2 hand edit ===== */
