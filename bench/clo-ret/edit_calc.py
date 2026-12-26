#!/usr/bin/env python3
"""edit_calc.py IN.c OUT.c [--no-typed]: the convention of docs/notes/CLO-RET.md applied by script to the C that
bin/elmficINTEG27b (c7768bc0) writes for a parser program over ParseLoop (calc-adapted with `case` in place of
Maybe.andThen and Maybe.map). A trial, not a patch: it relies on the shapes of the generated text.

Every function whose result is a parser result `Maybe ( Int, a )` returns the slots of rule 2 (fmn_s_iie, fmn_s_pie,
fmn_s_ieu) in place of the two cells; a case on such a result reads the slots; every parser closure gets a typed entry
(and a typed consuming entry) beside the one that returns fmn_word; the calls of unknown parsers (the generic
parseFrom clones) test `rsig`, call the typed entry and fall back to fmn_ap2_own and an unpack of the cells.

--no-typed: the closures get no typed entry, so every unknown call takes the fallback (the convention's worst case).
--inline: the test and the typed call are inlined into every calling function (one indirect call per site, which the
branch predictor follows better than one shared by all sites).
"""
import re, sys

src, dst = sys.argv[1:3]
typed = "--no-typed" not in sys.argv
inline = "--inline" in sys.argv
t = open(src).read()

# layouts: name of the payload struct -> (slots type, tag field, payload from slots, slots from payload, nothing, has a reference)
LAY = {
    "ii": dict(T="fmn_s_iie", rsig=1),
    "ip": dict(T="fmn_s_pie", rsig=2),
    "iu": dict(T="fmn_s_ieu", rsig=3),
}
HELPERS = r"""
/* ---- CLO-RET trial: parser results as slots ---- */
#define FL_ii_TAG(s) ((s).f2)
#define FL_ii_PAY(s) ((fmn_s_ii){ (s).f0, (s).f1 })
#define FL_ii_JUST(u) ((fmn_s_iie){ (u).f0, (u).f1, 0 })
#define FL_ii_NOTHING() ((fmn_s_iie){ 0, 0, 1 })
#define FL_ii_DROP(s) ((void)0)
#define FL_ii_DUP(s) ((void)0)
#define FL_iu_TAG(s) ((s).f1)
#define FL_iu_PAY(s) ((fmn_s_iu){ (s).f0, (s).f2 })
#define FL_iu_JUST(u) ((fmn_s_ieu){ (u).f0, 0, (u).f1 })
#define FL_iu_NOTHING() ((fmn_s_ieu){ 0, 1, 0 })
#define FL_iu_DROP(s) ((void)0)
#define FL_iu_DUP(s) ((void)0)
#define FL_ip_TAG(s) ((s).f2)
#define FL_ip_PAY(s) ((fmn_s_ip){ (s).f1, (s).f0 })
#define FL_ip_JUST(u) ((fmn_s_pie){ (u).f1, (u).f0, 0 })
#define FL_ip_NOTHING() ((fmn_s_pie){ fmn_dup(&fmn_nul0), 0, 1 })
#define FL_ip_DROP(s) fmn_drop((s).f0)
#define FL_ip_DUP(s) ((void)fmn_dup((s).f0))

/* the cells of a result, from its slots (consumed): what the entry that returns fmn_word does */
static fmn_ref FL_ii_BOX(fmn_s_iie s) {
  if (s.f2 == 0) {
    fmn_o_SiiE *b = (fmn_o_SiiE *)fmn_alloc(sizeof(fmn_o_SiiE), FMN_TAG_BOX, 0);
    fmn_o_p *j = (fmn_o_p *)fmn_alloc(sizeof(fmn_o_p), 0u, 1);
    b->s0 = s.f0; b->s1 = s.f1; j->r0 = &b->h;
    return &j->h;
  }
  return fmn_dup(&fmn_nul1);
}
static fmn_ref FL_iu_BOX(fmn_s_ieu s) {
  if (s.f1 == 0) {
    fmn_o_SiuE *b = (fmn_o_SiuE *)fmn_alloc(sizeof(fmn_o_SiuE), FMN_TAG_BOX, 0);
    fmn_o_p *j = (fmn_o_p *)fmn_alloc(sizeof(fmn_o_p), 0u, 1);
    b->s0 = s.f0; b->s1 = s.f2; j->r0 = &b->h;
    return &j->h;
  }
  return fmn_dup(&fmn_nul1);
}
static fmn_ref FL_ip_BOX(fmn_s_pie s) {
  if (s.f2 == 0) {
    fmn_o_SipE *b = (fmn_o_SipE *)fmn_alloc(sizeof(fmn_o_SipE), FMN_TAG_BOX, 1);
    fmn_o_p *j = (fmn_o_p *)fmn_alloc(sizeof(fmn_o_p), 0u, 1);
    b->s0 = s.f1; b->r0 = s.f0; j->r0 = &b->h;
    return &j->h;
  }
  fmn_drop(s.f0);
  return fmn_dup(&fmn_nul1);
}
/* the slots of a result, from its cells (consumed): the fallback of a call whose closure has no typed entry */
static fmn_s_iie FL_ii_UNFLAT(fmn_ref r) {
  fmn_s_iie s = { 0, 0, 1 };
  if (r->tag == 0u) { fmn_o_SiiE *b = (fmn_o_SiiE *)((fmn_o_p *)r)->r0; s.f0 = b->s0; s.f1 = b->s1; s.f2 = 0; }
  fmn_drop(r);
  return s;
}
static fmn_s_ieu FL_iu_UNFLAT(fmn_ref r) {
  fmn_s_ieu s = { 0, 1, 0 };
  if (r->tag == 0u) { fmn_o_SiuE *b = (fmn_o_SiuE *)((fmn_o_p *)r)->r0; s.f0 = b->s0; s.f2 = b->s1; s.f1 = 0; }
  fmn_drop(r);
  return s;
}
static fmn_s_pie FL_ip_UNFLAT(fmn_ref r) {
  fmn_s_pie s;
  if (r->tag == 0u) { fmn_o_SipE *b = (fmn_o_SipE *)((fmn_o_p *)r)->r0; s.f0 = fmn_dup(b->r0); s.f1 = b->s0; s.f2 = 0; }
  else { s.f0 = fmn_dup(&fmn_nul0); s.f1 = 0; s.f2 = 1; }
  fmn_drop(r);
  return s;
}
/* a call of an unknown function with 2 arguments that consumes it, the result as slots: one test of the code descriptor */
#define FL_APR2_OWN(L, T, RSIG) \
static T fmn_apr2_own_##L(fmn_ref f, uint32_t mask, fmn_word a0, fmn_word a1) { \
  const fmn_code *c = FMN_CLO(f)->code; \
  if (c->rsig == RSIG) { \
    T r; \
    if (f->rc == 1 && c->ownr != 0) return ((T (*)(fmn_ref, fmn_word, fmn_word))c->ownr)(f, a0, a1); \
    r = ((T (*)(fmn_ref, fmn_word, fmn_word))c->fnr)(f, a0, a1); \
    fmn_drop(f); \
    return r; \
  } \
  return FL_##L##_UNFLAT(fmn_ap2_own(f, mask, a0, a1).p); \
}
FL_APR2_OWN(ii, fmn_s_iie, 1u)
FL_APR2_OWN(ip, fmn_s_pie, 2u)
FL_APR2_OWN(iu, fmn_s_ieu, 3u)

"""


def sub1(a, b):
    global t
    assert t.count(a) == 1, (t.count(a), a[:70])
    t = t.replace(a, b)


sub1("typedef struct fmn_code { void (*fn)(void); unsigned arity; void (*own)(void); } fmn_code;",
     "typedef struct fmn_code { void (*fn)(void); unsigned arity; void (*own)(void); unsigned rsig; void (*fnr)(void); void (*ownr)(void); } fmn_code;")

start = t.index("/* c", t.index("static FMN_UNUSED void fmn_ffi_reentry"))
head, u = t[:start], t[start:]

FRE = re.compile(r"^static (\w+) ((?:f|entry)\d+\w*)\(([^\n]*)\) \{\n(.*?)\n\}\n", re.M | re.S)
funcs = {m.group(2): m for m in FRE.finditer(u)}

# ---- the functions whose result is a parser result, and its layout
BOXSEQ = re.compile(
    r"fmn_o_S(\w+)E \*(o\d+) = \(fmn_o_S\w+E \*\)fmn_alloc\(sizeof\(fmn_o_S\w+E\), FMN_TAG_BOX, \d+\);\n"
    r"(?:\s+o\d+->\w+ = (u\d+)\.f\d+;\n)+"
    r"\s+fmn_ref (a\d+) = \(&o\d+->h\);\n"
    r"\s+fmn_o_p \*(o\d+) = \(fmn_o_p \*\)fmn_(?:alloc\(|reuse\((\w+), )sizeof\(fmn_o_p\), 0u, 1\);\n"
    r"\s+o\d+->r0 = a\d+;\n")
KEY = {"ref": "ip", "i64": "ii", "unit": "iu"}
P = {}
for n, m in funcs.items():
    if m.group(1) != "fmn_ref" or n.startswith("entry"):
        continue
    body = m.group(4)
    ls = set(x.group(1) for x in BOXSEQ.finditer(body))
    if "fmn_ap2_own(v_f, 2u, fmn_w_i(v_i), fmn_w_p(v_s)).p;" in body:
        k = re.search(r"/\* c%s [^\n]*key: \(v0=(\w+)\)" % n.split("_")[0][1:], u)
        ls = {KEY[k.group(1)]}
    if ls:
        assert len(ls) == 1 and ls <= set(LAY), (n, ls)
        P[n] = ls.pop()
changed = True
while changed:
    changed = False
    for n, m in funcs.items():
        if m.group(1) != "fmn_ref" or n.startswith("entry") or n in P:
            continue
        for x in re.finditer(r"return (f\d+\w*)\(", m.group(4)):
            if x.group(1) in P:
                P[n] = P[x.group(1)]
                changed = True
                break

# ---- bodies
stats = dict(calls=0, just=0, nothing=0, entries=0)


def rewrite(name, ret, body):
    flat = {}          # variable -> layout
    out = []
    lay_here = P.get(name)
    if lay_here:
        def just(mm):
            stats["just"] += 1
            L = mm.group(1)
            free = "if (%s != NULL) fmn_free_obj(%s); " % (mm.group(6), mm.group(6)) if mm.group(6) else ""
            flat["(&%s->h)" % mm.group(5)] = L
            return "%s%s fl_%s = FL_%s_JUST(%s);\n" % (free, LAY[L]["T"], mm.group(5), L, mm.group(3))
        body = BOXSEQ.sub(just, body)
        for k in list(flat):
            body = body.replace(k, "fl_" + k[2:-4])
            flat["fl_" + k[2:-4]] = flat.pop(k)
        body, k = re.subn(r"fmn_ref (u\d+) = \(&fmn_nul1\);\n(\s+)fmn_dup\(\1\);\n\s+return \1;",
                          lambda mm: "return FL_%s_NOTHING();" % lay_here, body)
        stats["nothing"] += k
    for line in body.split("\n"):
        mm = re.match(r"(\s*)fmn_ref (\w+) = (f\d+\w*)\((.*)\);$", line)
        if mm and mm.group(3) in P:
            L = P[mm.group(3)]
            flat[mm.group(2)] = L
            stats["calls"] += 1
            line = "%s%s %s = %s(%s);" % (mm.group(1), LAY[L]["T"], mm.group(2), mm.group(3), mm.group(4))
        mm = re.match(r"(\s*)fmn_ref (\w+) = (\w+);$", line)
        if mm and mm.group(3) in flat:
            L = flat[mm.group(3)]
            flat[mm.group(2)] = L
            line = "%s%s %s = %s;" % (mm.group(1), LAY[L]["T"], mm.group(2), mm.group(3))
        for v, L in flat.items():
            if v not in line:
                continue
            line = line.replace("((fmn_hdr *)(%s))->tag == 0u" % v, "FL_%s_TAG(%s) == 0" % (L, v))
            line = line.replace("((fmn_hdr *)(%s))->tag == 1u" % v, "FL_%s_TAG(%s) != 0" % (L, v))
            line = re.sub(r"\(fmn_s_%s\)\{ \(\(fmn_o_S%sE \*\)\(\(\(fmn_o_p \*\)\(%s\)\)->r0\)\)->\w+, \(\(fmn_o_S%sE \*\)\(\(\(fmn_o_p \*\)\(%s\)\)->r0\)\)->\w+ \}"
                          % (L, L, v, L, v), "FL_%s_PAY(%s)" % (L, v), line)
            line = line.replace("fmn_drop(%s);" % v, "FL_%s_DROP(%s);" % (L, v))
            line = line.replace("fmn_dup(%s);" % v, "FL_%s_DUP(%s);" % (L, v))
        out.append(line)
    body = "\n".join(out)
    if lay_here and "fmn_ap2_own(v_f, 2u, fmn_w_i(v_i), fmn_w_p(v_s)).p;" in body:
        body = body.replace("fmn_ap2_own(v_f, 2u, fmn_w_i(v_i), fmn_w_p(v_s)).p;",
                            "fmn_apr2_own_%s(v_f, 2u, fmn_w_i(v_i), fmn_w_p(v_s));" % lay_here)
    return body


res = []
pos = 0
for m in FRE.finditer(u):
    res.append(u[pos:m.start()])
    pos = m.end()
    ret, name, params, body = m.groups()
    if name.startswith("entry"):
        call = re.search(r"return fmn_w_p\((f\d+\w*)\((.*)\)\);$", body, re.M)
        var = re.search(r"fmn_ref (rv\d+) = (f\d+\w*)\(", body)
        callee = call.group(1) if call else var.group(2) if var else None
        if callee in P:
            L = P[callee]
            T = LAY[L]["T"]
            stats["entries"] += 1
            if call:
                typed_body = body.replace(call.group(0), "return %s(%s);" % (callee, call.group(2)))
                boxed_body = body.replace(call.group(0), "return fmn_w_p(FL_%s_BOX(%s(%s)));" % (L, callee, call.group(2)))
            else:
                typed_body = body.replace("fmn_ref " + var.group(1), T + " " + var.group(1)).replace("return fmn_w_p(%s);" % var.group(1), "return %s;" % var.group(1))
                boxed_body = body.replace("fmn_ref " + var.group(1), T + " " + var.group(1)).replace("return fmn_w_p(%s);" % var.group(1), "return fmn_w_p(FL_%s_BOX(%s));" % (L, var.group(1)))
            assert typed_body != body and boxed_body != body, name
            res.append("static fmn_word %s(%s) {\n%s\n}\n" % (name, params, boxed_body))
            res.append("static %s %sr(%s) {\n%s\n}\n" % (T, name, params, typed_body))
            continue
        res.append(m.group(0))
        continue
    body = rewrite(name, ret, body)
    if name in P:
        ret = LAY[P[name]]["T"]
    res.append("static %s %s(%s) {\n%s\n}\n" % (ret, name, params, body))
res.append(u[pos:])
u = "".join(res)

# ---- the code descriptors of the parser closures
def code(mm):
    n, own = mm.group(1), mm.group(3)
    m0 = funcs.get("entry" + n)
    if not m0:
        return mm.group(0)
    body = m0.group(4)
    c = re.search(r"(?:return fmn_w_p\(|fmn_ref rv\d+ = )(f\d+\w*)\(", body)
    if not c or c.group(1) not in P or mm.group(2) != "2" or not typed:
        return mm.group(0)
    L = P[c.group(1)]
    ownr = "0" if own == "0" else "(void (*)(void))entry%s_ownr" % n
    return "static const fmn_code code%s = { (void (*)(void))entry%s, 2u, %s, %du, (void (*)(void))entry%sr, %s };" % (n, n, own, LAY[L]["rsig"], n, ownr)


u = re.sub(r"static const fmn_code code(\d+) = \{ \(void \(\*\)\(void\)\)entry\d+, (\d+)u, ((?:\(void \(\*\)\(void\)\))?\w+) \};", code, u)

# ---- prototypes
def proto(mm):
    return "static %s %s(" % (LAY[P[mm.group(1)]]["T"], mm.group(1)) if mm.group(1) in P else mm.group(0)


head = re.sub(r"^static fmn_ref (f\d+\w*)\(", proto, head, flags=re.M)
u = re.sub(r"^static fmn_ref (f\d+\w*)\((?=[^\n]*\);$)", proto, u, flags=re.M)
if inline:
    HELPERS = HELPERS.replace("static T fmn_apr2_own_##L(", "static inline FMN_ALWAYS_INLINE T fmn_apr2_own_##L(")
    for n, m in funcs.items():
        if "fmn_ap2_own(v_f, 2u, fmn_w_i(v_i), fmn_w_p(v_s)).p;" in m.group(4):
            T = LAY[P[n]]["T"]
            assert u.count("static %s %s(" % (T, n)) == 2
            u = u.replace("static %s %s(" % (T, n), "static inline FMN_ALWAYS_INLINE %s %s(" % (T, n))
first = FRE.search(u).start()          # after the type definitions and the prototypes
open(dst, "w").write(head + u[:first] + HELPERS + u[first:])
sys.stderr.write("parser functions %d, %s\n" % (len(P), stats))
