#!/usr/bin/env python3
"""edit_cm.py VARIANT IN.c OUT.c: the convention of docs/notes/CLO-RET.md applied by hand to the C that bin/elmficINTEG27b
(c7768bc0) writes for bench/notes/repro/closure-maybe (`make src/Main.fic --optimize --output=IN.c`). It relies on
generated names, so on that compiler only. A trial, not a patch.

    typed     fic_code gets { rsig, fnr }; both parser closures have a typed entry; `sum` tests rsig, calls fnr and
              falls back to fic_ap2 and an unpack of the boxed result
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
sub("typedef struct fic_code { void (*fn)(void); unsigned arity; void (*own)(void); } fic_code;",
    "typedef struct fic_code { void (*fn)(void); unsigned arity; void (*own)(void); unsigned rsig; void (*fnr)(void); } fic_code;")

RSIG = "1u   /* arity 2, result Maybe ( i64, i64 ) as fic_s_iie */"
typed79 = """#define FIC_RSIG_2_iie %s
static fic_s_iie f90_lambda(int64_t v_i_k3, fic_ref v_v_k3);
static fic_s_iie entry79r(fic_ref self, fic_word a0, fic_word a1) { (void)self; fic_s_iie r = f90_lambda(a0.i, a1.p); fic_drop(a1.p); return r; }
""" % RSIG
typed12 = """static fic_s_iie entry12r(fic_ref self, fic_word a0, fic_word a1) {
  fic_s_iie r = { 0, 0, 1 };
  int64_t i = a0.i;
  fic_ref v = a1.p;
  (void)self;
  if (INT64_C(0) <= i && i < FIC_VECTOR_LEN(v)) r = (fic_s_iie){ FIC_ADD64(i, INT64_C(1)), FIC_VECTOR_GET(v, int64_t, i), 0 };
  fic_drop(v);
  return r;
}
"""
if variant == "typed":
    sub("static const fic_code code79 = { (void (*)(void))entry79, 2u, 0 };",
        typed79 + "static const fic_code code79 = { (void (*)(void))entry79, 2u, 0, FIC_RSIG_2_iie, (void (*)(void))entry79r };")
    sub("static const fic_code code12 = { (void (*)(void))entry12, 2u, 0 };",
        typed12 + "static const fic_code code12 = { (void (*)(void))entry12, 2u, 0, FIC_RSIG_2_iie, (void (*)(void))entry12r };")
elif variant == "fallback":
    sub("static const fic_code code79 = { (void (*)(void))entry79, 2u, 0 };",
        "#define FIC_RSIG_2_iie %s\nstatic const fic_code code79 = { (void (*)(void))entry79, 2u, 0 };" % RSIG)
else:
    sys.exit("unknown variant " + variant)

i, j = function("static int64_t f27_sum(fic_ref v_p, int64_t v_i, int64_t v_acc, fic_ref v_v) {")
t = t[:i] + """/* the boxed result of a closure of another kind, as the slots: consumes r */
static fic_s_iie fic_unflat_iie(fic_ref r) {
  fic_s_iie s = { 0, 0, 1 };
  if (r->tag == 0u) { fic_o_SiiE *b = (fic_o_SiiE *)((fic_o_p *)r)->r0; s.f0 = b->s0; s.f1 = b->s1; s.f2 = 0; }
  fic_drop(r);
  return s;
}
static int64_t f27_sum(fic_ref v_p, int64_t v_i, int64_t v_acc, fic_ref v_v) {
  for (;;) {
    const fic_code *c = FIC_CLO(v_p)->code;
    fic_s_iie s;
    fic_dup(v_v);
    if (c->rsig == FIC_RSIG_2_iie) s = ((fic_s_iie (*)(fic_ref, fic_word, fic_word))c->fnr)(v_p, fic_w_i(v_i), fic_w_p(v_v));
    else s = fic_unflat_iie(fic_ap2(v_p, 2u, fic_w_i(v_i), fic_w_p(v_v)).p);
    if (s.f2 != 0) { fic_drop(v_v); return v_acc; }
    v_i = s.f0;
    v_acc = FIC_ADD64(v_acc, s.f1);
  }
}
""" + t[j:]
open(dst, "w").write(t)
