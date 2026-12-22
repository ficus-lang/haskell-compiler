/* ===== REUSE-2 hand edit of elm/core Dict (Dict Int Int): what the proposed rules would generate =====
   no switch: REUSE-2 core: nested cells and enum literals give tokens; a scrutinee parameter with such a case is owned
   D_LATE   the drop of a scrutinee that another arm still uses is specialized per arm (removeHelp)
   D_TOK    a token that the arm would free is given to `balance` (with R2_SKIP: as if balance were inlined)
   R2_SKIP  a non-null token keeps its unchanged fields;  R2_VOL  pattern loads of 8-byte fields are volatile reads */
typedef fic_o_eiipp N;
#define NN(p) ((N *)(p))
#if defined(R2_VOL)
#  define LDR(lv) (*(fic_ref volatile *)&(lv))
#  define LDI(lv) (*(int64_t volatile *)&(lv))
#else
#  define LDR(lv) (lv)
#  define LDI(lv) (lv)
#endif
#define F_L(p) LDR(NN(p)->r0)
#define F_R(p) LDR(NN(p)->r1)
#define F_C(p) (NN(p)->s0)
#define F_K(p) LDI(NN(p)->s1)
#define F_V(p) LDI(NN(p)->s2)
#define IS_RED(p) ((p)->tag == 0u && NN(p)->s0 == 0)
#define IS_BLACK(p) ((p)->tag == 0u && NN(p)->s0 == 1)
#define UNIQ(p) ((p)->rc == 1)
#define EMPTY (fic_dup(&fic_nul1))
#define TFREE(t) do { if ((t) != NULL) fic_free_obj(t); } while (0)
enum { KC = 1, KK = 2, KV = 4, KL = 8, KR = 16 };
static inline FIC_ALWAYS_INLINE fic_ref r2_mk(fic_ref tok, uint8_t c, int64_t k, int64_t v, fic_ref l, fic_ref r) {
  N *o = (N *)fic_reuse(tok, sizeof(N), 0u, 2);
  o->s0 = c; o->s1 = k; o->s2 = v; o->r0 = l; o->r1 = r;
  return (&o->h);
}
/* build in the cell of `tok`; `keep`: the fields that the cell already holds */
static inline FIC_ALWAYS_INLINE fic_ref r2_upd(fic_ref tok, int keep, uint8_t c, int64_t k, int64_t v, fic_ref l, fic_ref r) {
#ifdef R2_SKIP
  if (tok != NULL) {
    N *o = NN(tok);
    if (!(keep & KC)) o->s0 = c;
    if (!(keep & KK)) o->s1 = k;
    if (!(keep & KV)) o->s2 = v;
    if (!(keep & KL)) o->r0 = l;
    if (!(keep & KR)) o->r1 = r;
    return tok;
  }
#endif
  (void)keep;
  return r2_mk(tok, c, k, v, l, r);
}
#if defined(D_TOK) && defined(R2_SKIP)
#  define BAL_ATTR static inline FIC_ALWAYS_INLINE
#else
#  define BAL_ATTR static
#endif

/* tok: a free cell of the caller (or NULL); keep: which of color/key/value/left/right that cell holds at the same place */
BAL_ATTR fic_ref r2_balance(fic_ref tok, int keep, uint8_t color, int64_t key, int64_t value, fic_ref left, fic_ref right) {
  if (IS_RED(right)) {
    int64_t rK = F_K(right), rV = F_V(right); fic_ref rLeft = F_L(right), rRight = F_R(right);
    fic_ref tR = NULL;
    if (UNIQ(right)) tR = right; else { fic_dup(rLeft); fic_dup(rRight); fic_drop_shared(right); }
    if (IS_RED(left)) {
      int64_t lK = F_K(left), lV = F_V(left); fic_ref lLeft = F_L(left), lRight = F_R(left);
      fic_ref tL = NULL;
      if (UNIQ(left)) tL = left; else { fic_dup(lLeft); fic_dup(lRight); fic_drop_shared(left); }
      fic_ref a1 = r2_upd(tL, KK|KV|KL|KR, 1, lK, lV, lLeft, lRight);
      fic_ref a2 = r2_upd(tR, KK|KV|KL|KR, 1, rK, rV, rLeft, rRight);
      return r2_upd(tok, keep & (KK|KV), 0, key, value, a1, a2);
    } else {
      fic_ref a1 = r2_upd(tok, keep & (KK|KV|KL), 0, key, value, left, rLeft);
      return r2_upd(tR, KK|KV|KR, color, rK, rV, a1, rRight);
    }
  } else {
    if (IS_RED(left) && IS_RED(NN(left)->r0)) {
      int64_t lK = F_K(left), lV = F_V(left); fic_ref LL = F_L(left), lRight = F_R(left);
      int64_t llK = F_K(LL), llV = F_V(LL); fic_ref llLeft = F_L(LL), llRight = F_R(LL);
      fic_ref tL = NULL, tLL = NULL;
      if (UNIQ(left)) { tL = left; if (UNIQ(LL)) tLL = LL; else { fic_dup(llLeft); fic_dup(llRight); fic_drop_shared(LL); } }
      else { fic_dup(llLeft); fic_dup(llRight); fic_dup(lRight); fic_drop_shared(left); }
      fic_ref a1 = r2_upd(tLL, KK|KV|KL|KR, 1, llK, llV, llLeft, llRight);
      fic_ref a2 = r2_upd(tok, keep & (KK|KV|KR), 1, key, value, lRight, right);
      return r2_upd(tL, KC|KK|KV, 0, lK, lV, a1, a2);
    } else {
      return r2_upd(tok, keep, color, key, value, left, right);
    }
  }
}
static fic_ref F_balance(uint8_t color, int64_t key, int64_t value, fic_ref left, fic_ref right) {
  return r2_balance(NULL, 0, color, key, value, left, right);
}
#ifdef D_TOK
#  define GIVE(tok) (void)0
#else
#  define GIVE(tok) do { TFREE(tok); tok = NULL; } while (0)      /* today: the arm has no application, the token is freed at its start */
#endif

static fic_ref F_insertHelp(int64_t key, int64_t value, fic_ref dict) {
  if (dict->tag == 1u) {
    fic_drop(dict);
    fic_ref l = EMPTY; fic_ref r = EMPTY;
    return r2_mk(NULL, 0, key, value, l, r);
  }
  uint8_t nColor = F_C(dict); int64_t nKey = F_K(dict), nValue = F_V(dict); fic_ref nLeft = F_L(dict), nRight = F_R(dict);
  fic_ref tok = NULL;
  if (UNIQ(dict)) tok = dict; else { fic_dup(nLeft); fic_dup(nRight); fic_drop_shared(dict); }
  if (key < nKey) {
    GIVE(tok);
    fic_ref n = F_insertHelp(key, value, nLeft);
    return r2_balance(tok, KC|KK|KV|KR, nColor, nKey, nValue, n, nRight);
  } else if (key == nKey) {
    return r2_upd(tok, KC|KK|KL|KR, nColor, nKey, value, nLeft, nRight);
  } else {
    GIVE(tok);
    fic_ref n = F_insertHelp(key, value, nRight);
    return r2_balance(tok, KC|KK|KV|KL, nColor, nKey, nValue, nLeft, n);
  }
}

/* case x of RBNode Red k v l r -> RBNode Black k v l r; x -> x */
static inline FIC_ALWAYS_INLINE fic_ref r2_blacken(fic_ref x) {
  if (IS_RED(x)) {
    int64_t k = F_K(x), v = F_V(x); fic_ref l = F_L(x), r = F_R(x);
    fic_ref tok = NULL;
    if (UNIQ(x)) tok = x; else { fic_dup(l); fic_dup(r); fic_drop_shared(x); }
    return r2_upd(tok, KK|KV|KL|KR, 1, k, v, l, r);
  }
  return x;
}
static fic_ref F_insert(int64_t key, int64_t value, fic_ref dict) { return r2_blacken(F_insertHelp(key, value, dict)); }

#ifdef HAVE_REMOVE
/* the second arm of moveRedLeft and moveRedRight: both children are nodes, colours flipped */
static inline FIC_ALWAYS_INLINE fic_ref r2_flip(fic_ref dict) {
  int64_t k = F_K(dict), v = F_V(dict); fic_ref L = F_L(dict), R = F_R(dict);
  int64_t lK = F_K(L), lV = F_V(L); fic_ref lLeft = F_L(L), lRight = F_R(L);
  int64_t rK = F_K(R), rV = F_V(R); fic_ref rLeft = F_L(R), rRight = F_R(R);
  fic_ref tD = NULL, tL = NULL, tR = NULL;
  if (UNIQ(dict)) {
    tD = dict;
    if (UNIQ(L)) tL = L; else { fic_dup(lLeft); fic_dup(lRight); fic_drop_shared(L); }
    if (UNIQ(R)) tR = R; else { fic_dup(rLeft); fic_dup(rRight); fic_drop_shared(R); }
  } else { fic_dup(lLeft); fic_dup(lRight); fic_dup(rLeft); fic_dup(rRight); fic_drop_shared(dict); }
  fic_ref aL = r2_upd(tL, KK|KV|KL|KR, 0, lK, lV, lLeft, lRight);
  fic_ref aR = r2_upd(tR, KK|KV|KL|KR, 0, rK, rV, rLeft, rRight);
  return r2_upd(tD, KK|KV, 1, k, v, aL, aR);
}

static fic_ref F_moveRedLeft(fic_ref dict) {
  if (dict->tag == 0u && NN(dict)->r0->tag == 0u && NN(dict)->r1->tag == 0u) {
    if (IS_RED(NN(NN(dict)->r1)->r0)) {
      int64_t k = F_K(dict), v = F_V(dict); fic_ref L = F_L(dict), R = F_R(dict);
      int64_t lK = F_K(L), lV = F_V(L); fic_ref lLeft = F_L(L), lRight = F_R(L);
      int64_t rK = F_K(R), rV = F_V(R); fic_ref RL = F_L(R), rRight = F_R(R);
      int64_t rlK = F_K(RL), rlV = F_V(RL); fic_ref rlL = F_L(RL), rlR = F_R(RL);
      fic_ref tD = NULL, tL = NULL, tR = NULL, tRL = NULL;
      if (UNIQ(dict)) {
        tD = dict;
        if (UNIQ(L)) tL = L; else { fic_dup(lLeft); fic_dup(lRight); fic_drop_shared(L); }
        if (UNIQ(R)) { tR = R; if (UNIQ(RL)) tRL = RL; else { fic_dup(rlL); fic_dup(rlR); fic_drop_shared(RL); } }
        else { fic_dup(rlL); fic_dup(rlR); fic_dup(rRight); fic_drop_shared(R); }
      } else { fic_dup(lLeft); fic_dup(lRight); fic_dup(rlL); fic_dup(rlR); fic_dup(rRight); fic_drop_shared(dict); }
      fic_ref aL = r2_upd(tL, KK|KV|KL|KR, 0, lK, lV, lLeft, lRight);
      fic_ref a1 = r2_upd(tD, KK|KV, 1, k, v, aL, rlL);
      fic_ref a2 = r2_upd(tR, KK|KV|KR, 1, rK, rV, rlR, rRight);
      return r2_upd(tRL, KC|KK|KV, 0, rlK, rlV, a1, a2);
    }
    return r2_flip(dict);
  }
  return dict;
}

static fic_ref F_moveRedRight(fic_ref dict) {
  if (dict->tag == 0u && NN(dict)->r0->tag == 0u && NN(dict)->r1->tag == 0u) {
    if (IS_RED(NN(NN(dict)->r0)->r0)) {
      int64_t k = F_K(dict), v = F_V(dict); fic_ref L = F_L(dict), R = F_R(dict);
      int64_t lK = F_K(L), lV = F_V(L); fic_ref LL = F_L(L), lRight = F_R(L);
      int64_t llK = F_K(LL), llV = F_V(LL); fic_ref llLeft = F_L(LL), llRight = F_R(LL);
      int64_t rK = F_K(R), rV = F_V(R); fic_ref rLeft = F_L(R), rRight = F_R(R);
      fic_ref tD = NULL, tL = NULL, tLL = NULL, tR = NULL;
      if (UNIQ(dict)) {
        tD = dict;
        if (UNIQ(L)) { tL = L; if (UNIQ(LL)) tLL = LL; else { fic_dup(llLeft); fic_dup(llRight); fic_drop_shared(LL); } }
        else { fic_dup(llLeft); fic_dup(llRight); fic_dup(lRight); fic_drop_shared(L); }
        if (UNIQ(R)) tR = R; else { fic_dup(rLeft); fic_dup(rRight); fic_drop_shared(R); }
      } else { fic_dup(llLeft); fic_dup(llRight); fic_dup(lRight); fic_dup(rLeft); fic_dup(rRight); fic_drop_shared(dict); }
      fic_ref aLL = r2_upd(tLL, KK|KV|KL|KR, 1, llK, llV, llLeft, llRight);
      fic_ref aR = r2_upd(tR, KK|KV|KL|KR, 0, rK, rV, rLeft, rRight);
      fic_ref a2 = r2_upd(tD, KK|KV, 1, k, v, lRight, aR);
      return r2_upd(tL, KK|KV, 0, lK, lV, aLL, a2);
    }
    return r2_flip(dict);
  }
  return dict;
}

/* left is owned here (its case is a reuse candidate); dict is dropped before the cell of left is tested */
static fic_ref F_removeHelpPrepEQGT(int64_t targetKey, fic_ref dict, uint8_t color, int64_t key, int64_t value, fic_ref left, fic_ref right) {
  (void)targetKey;
  if (IS_RED(left)) {
    int64_t lK = F_K(left), lV = F_V(left); fic_ref lLeft = F_L(left), lRight = F_R(left);
    fic_drop(dict);
    fic_ref tL = NULL;
    if (UNIQ(left)) tL = left; else { fic_dup(lLeft); fic_dup(lRight); fic_drop_shared(left); }
    fic_ref a1 = r2_mk(NULL, 0, key, value, lRight, right);
    return r2_upd(tL, KK|KV|KL, color, lK, lV, lLeft, a1);
  }
  fic_drop(left);
  if (IS_BLACK(right) && (IS_BLACK(NN(right)->r0) || NN(right)->r0->tag == 1u)) { fic_drop(right); return F_moveRedRight(dict); }
  fic_drop(right);
  return dict;
}

static fic_ref F_removeHelp(int64_t targetKey, fic_ref dict);
static fic_ref F_removeHelpEQGT(int64_t targetKey, fic_ref dict) {
  if (dict->tag == 0u) {
    uint8_t color = F_C(dict); int64_t key = F_K(dict), value = F_V(dict); fic_ref left = F_L(dict), right = F_R(dict);
    fic_ref tok = NULL;
    if (UNIQ(dict)) tok = dict; else { fic_dup(left); fic_dup(right); fic_drop_shared(dict); }
    GIVE(tok);
    if (targetKey == key) {
      fic_dup(right);
      fic_ref mn = F_getMin(right);
      if (mn->tag == 0u) {
        int64_t minKey = F_K(mn), minValue = F_V(mn);
        fic_drop(mn);
        fic_ref a = F_removeMin(right);
        return r2_balance(tok, KC|KL, color, minKey, minValue, left, a);
      }
      TFREE(tok);
      fic_drop(left); fic_drop(mn); fic_drop(right);
      return EMPTY;
    }
    fic_ref a = F_removeHelp(targetKey, right);
    return r2_balance(tok, KC|KK|KV|KL, color, key, value, left, a);
  }
  fic_drop(dict);
  return EMPTY;
}

static fic_ref F_removeHelp(int64_t targetKey, fic_ref dict) {
  if (dict->tag == 1u) { fic_drop(dict); return EMPTY; }
  uint8_t color = F_C(dict); int64_t key = F_K(dict), value = F_V(dict); fic_ref left = F_L(dict), right = F_R(dict);
#ifndef D_LATE
  fic_dup(left); fic_dup(right);                 /* today: dict is used by some arm, so its variables are counted here */
#endif
  if (targetKey < key) {
    if (IS_BLACK(left) && !IS_RED(NN(left)->r0)) {
#ifndef D_LATE
      fic_drop(left); fic_drop(right);
#endif
      fic_ref m = F_moveRedLeft(dict);
      if (m->tag == 0u) {
        uint8_t nColor = F_C(m); int64_t nKey = F_K(m), nValue = F_V(m); fic_ref nLeft = F_L(m), nRight = F_R(m);
        fic_ref tok = NULL;
        if (UNIQ(m)) tok = m; else { fic_dup(nLeft); fic_dup(nRight); fic_drop_shared(m); }
        GIVE(tok);
        fic_ref n = F_removeHelp(targetKey, nLeft);
        return r2_balance(tok, KC|KK|KV|KR, nColor, nKey, nValue, n, nRight);
      }
      fic_drop(m);
      return EMPTY;
    } else {
      /* RBNode color key value (removeHelp targetKey left) right */
#ifdef D_LATE
      fic_ref tok = NULL;
      if (UNIQ(dict)) tok = dict; else { fic_dup(left); fic_dup(right); fic_drop_shared(dict); }
      fic_ref n = F_removeHelp(targetKey, left);
      return r2_upd(tok, KC|KK|KV|KR, color, key, value, n, right);
#else
      fic_drop(dict);
      fic_ref n = F_removeHelp(targetKey, left);
      return r2_mk(NULL, color, key, value, n, right);
#endif
    }
  } else {
#ifdef D_LATE
    fic_dup(left); fic_dup(right);
#endif
    fic_ref p = F_removeHelpPrepEQGT(targetKey, dict, color, key, value, left, right);
    return F_removeHelpEQGT(targetKey, p);
  }
}

static fic_ref F_remove(int64_t key, fic_ref dict) { return r2_blacken(F_removeHelp(key, dict)); }
#endif
/* ===== end of the REUSE-2 hand edit ===== */
