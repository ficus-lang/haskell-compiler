#!/usr/bin/env python3
"""edit_cm.py VARIANT IN.c OUT.c: the convention of docs/notes/CLO-RET.md applied by hand to the C that bin/elmficINTEG27b
(c7768bc0) writes for bench/notes/repro/closure-maybe (`make src/Main.fmn --optimize --output=IN.c`). It relies on
generated names, so on that compiler only. A trial, not a patch.

    typed     fmn_code gets { rsig, fnr }; both parser closures have a typed entry; `sum` tests rsig, calls fnr and
              falls back to fmn_ap2 and an unpack of the boxed result
    fallback  the same `sum`, but no closure has a typed entry: every call takes the fallback (its cost)
"""
import sys

variant, src, dst = sys.argv[1:]
t = open(src).read()


def sub(a, b):
    global t
    assert t.count(a) == 1, (t.count(a), a[:70])
    t = t.replace(a, b)


def function(start):
    i = t.rindex(start)
    return i, t.index("\n}\n", i) + 3


# the code descriptor: every initialiser that stops after `own` leaves rsig 0 (runtime closures, partial applications, FFI)
sub("typedef struct fmn_code { void (*fn)(void); unsigned arity; void (*own)(void); } fmn_code;",
    "typedef struct fmn_code { void (*fn)(void); unsigned arity; void (*own)(void); unsigned rsig; void (*fnr)(void); } fmn_code;")

RSIG = "1u   /* arity 2, result Maybe ( i64, i64 ) as fmn_s_iie */"
typed79 = """#define FMN_RSIG_2_iie %s
static fmn_s_iie f90_lambda(int64_t v_i_k3, fmn_ref v_v_k3);
static fmn_s_iie entry79r(fmn_ref self, fmn_word a0, fmn_word a1) { (void)self; fmn_s_iie r = f90_lambda(a0.i, a1.p); fmn_drop(a1.p); return r; }
""" % RSIG
typed12 = """static fmn_s_iie entry12r(fmn_ref self, fmn_word a0, fmn_word a1) {
  fmn_s_iie r = { 0, 0, 1 };
  int64_t i = a0.i;
  fmn_ref v = a1.p;
  (void)self;
  if (INT64_C(0) <= i && i < FMN_VECTOR_LEN(v)) r = (fmn_s_iie){ FMN_ADD64(i, INT64_C(1)), FMN_VECTOR_GET(v, int64_t, i), 0 };
  fmn_drop(v);
  return r;
}
"""
if variant == "typed":
    sub("static const fmn_code code79 = { (void (*)(void))entry79, 2u, 0 };",
        typed79 + "static const fmn_code code79 = { (void (*)(void))entry79, 2u, 0, FMN_RSIG_2_iie, (void (*)(void))entry79r };")
    sub("static const fmn_code code12 = { (void (*)(void))entry12, 2u, 0 };",
        typed12 + "static const fmn_code code12 = { (void (*)(void))entry12, 2u, 0, FMN_RSIG_2_iie, (void (*)(void))entry12r };")
elif variant == "fallback":
    sub("static const fmn_code code79 = { (void (*)(void))entry79, 2u, 0 };",
        "#define FMN_RSIG_2_iie %s\nstatic const fmn_code code79 = { (void (*)(void))entry79, 2u, 0 };" % RSIG)
else:
    sys.exit("unknown variant " + variant)

i, j = function("static int64_t f27_sum(fmn_ref v_p, int64_t v_i, int64_t v_acc, fmn_ref v_v) {")
t = t[:i] + """/* the boxed result of a closure of another kind, as the slots: consumes r */
static fmn_s_iie fmn_unflat_iie(fmn_ref r) {
  fmn_s_iie s = { 0, 0, 1 };
  if (r->tag == 0u) { fmn_o_SiiE *b = (fmn_o_SiiE *)((fmn_o_p *)r)->r0; s.f0 = b->s0; s.f1 = b->s1; s.f2 = 0; }
  fmn_drop(r);
  return s;
}
static int64_t f27_sum(fmn_ref v_p, int64_t v_i, int64_t v_acc, fmn_ref v_v) {
  for (;;) {
    const fmn_code *c = FMN_CLO(v_p)->code;
    fmn_s_iie s;
    fmn_dup(v_v);
    if (c->rsig == FMN_RSIG_2_iie) s = ((fmn_s_iie (*)(fmn_ref, fmn_word, fmn_word))c->fnr)(v_p, fmn_w_i(v_i), fmn_w_p(v_v));
    else s = fmn_unflat_iie(fmn_ap2(v_p, 2u, fmn_w_i(v_i), fmn_w_p(v_v)).p);
    if (s.f2 != 0) { fmn_drop(v_v); return v_acc; }
    v_i = s.f0;
    v_acc = FMN_ADD64(v_acc, s.f1);
  }
}
""" + t[j:]
open(dst, "w").write(t)
