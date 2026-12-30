#!/usr/bin/env python3
"""jsc/run.py -- JS-a (docs/JS-FEATURES-DESIGN.md section 5): the same Firmiana program built to JavaScript and to C, run under node
(firmiana-tests/effects2/ref/run.js) and as a binary; their stdout must be equal.

Cases (JS-a: the sized integers up to 32 bits and Float32, whose operators need slice JS-d, so the programs call the members by name):
  fuzz-<seed>   the generator of the sized fuzz (sized/fuzz.py) with MEMBERS on, restricted to Int8 .. Word32 and Float32, seeds 1..N;
                the C output is also checked against the Python model (sizedmodel.py)
  f32print-<k>  Float32.toString over random 32 bit patterns (and every special value), seeds 1..K
  edge          boundary values of every type (division by 0, minBound // -1, shift counts, fromInt truncation, fromString)
  known-*       programs whose outputs differ for a known reason (the KNOWN list), kept to show the mechanism and the limit
  jsd1-*        JS-d1: operators and constrained calls at custom and sized types, elaborated for JavaScript (jsc/jsd1.py)
  jsd2-*        JS-d2: dictionary passing (rule 2), members with requirements (rule 3), max/min/clamp, literals, let-polymorphic uses (jsc/jsd2.py)
  jsd3-*        JS-d3: selectors and inferred requirements (rule 5), let copies, `eq` members inside containers, compare on lists and tuples (jsc/jsd3.py)
  fuzz64-<seed> JS-b: the sized fuzz for Int64 and Word64 with operators (sized/fuzz.py JS64: Int64 within 2^53, Word64 full range);
                the C output is also checked against the Python model
  jsb-*         JS-b: Word64 as a BigInt, Int64/Bitwise64, a C build then a JavaScript build in one project, Word64 ports (jsc/jsb.py)
  jsc2-*        JS-c2: Vector at every element type (typed kinds), polymorphic helpers, ==, compare and Debug.toString (jsc/jsc2.py)
  vfuzz-<seed>  JS-c2: the sized fuzz with every value stored in a typed Vector and read back (sized/fuzz.py VECTOR), Int8 .. Float32;
  vfuzz64-<seed>  the same for Int64 (within 2^53) and Word64; the C output is also checked against the Python model

Statuses: SAME (equal), DIFF (differ, not known), KNOWN (differ, listed in KNOWN), JS-REFUSED / C-REFUSED (the build or the run of
that side failed). Exit status 1 on any DIFF or refusal.
  python3 firmiana-tests/jsc/run.py --elm BIN [--seeds 40] [--seeds64 40] [--vseeds 10] [--f32 4] [--only NAME,...] [-j 2] [--keep]
"""
import argparse, concurrent.futures as cf, json, os, random, shutil, struct, subprocess, sys, tempfile, threading

HERE = os.path.dirname(os.path.abspath(__file__))
TESTS = os.path.dirname(HERE)
sys.path.insert(0, os.path.join(TESTS, "sized"))
import fuzz                                                              # noqa: E402
sys.path.insert(0, TESTS)
import fmnsource                                                         # noqa: E402  (fix/elm-strict)
from sizedmodel import BY_NAME                                           # noqa: E402
import numpy as np                                                       # noqa: E402
import jsd1                                                              # noqa: E402  (JS-d1 cases, jsc/jsd1.py)
import jsd2                                                              # noqa: E402  (JS-d2 cases, jsc/jsd2.py)
import jsd3                                                              # noqa: E402  (JS-d3 cases, jsc/jsd3.py)
import jsc2                                                              # noqa: E402  (JS-c2 cases, jsc/jsc2.py)
import jsb                                                               # noqa: E402  (JS-b cases, jsc/jsb.py)
import workerhome                                                       # noqa: E402  GATES-speed: one ELM_HOME per worker thread

RUNJS = os.path.join(TESTS, "effects2", "ref", "run.js")
JSA_TYPES = ["Int8", "Int16", "Int32", "Word8", "Word16", "Word32", "Float32"]

# case -> reason; a listed case must still differ (a listed case that agrees is reported, so the entry can be removed)
KNOWN = {
    "known-debug-float32": "Debug.toString of a Float32 prints the double on JavaScript (0.10000000149011612), the float on C (0.1): "
                           "the printer needs the type (elaboration, slice JS-d)",
}
KNOWN.update(jsc2.KNOWN)


def root():
    d = HERE
    while d != os.path.dirname(d):
        if os.path.isdir(os.path.join(d, "elm-home-difftest")) and os.path.isdir(os.path.join(d, "bin")): return d
        d = os.path.dirname(d)
    sys.exit("workspace root not found")


def worker(imports, defs, items):
    """a Platform.worker that logs each String of `items` (Elm expressions) with Debug.log "r" """
    return ("module Main exposing (main)\n\n" + "\n".join(imports) + "\n\n\n" + "\n\n".join(defs) + """

logAll : List String -> ()
logAll items =
    List.foldl (\\s acc -> let _ = Debug.log "r" s in acc) () items


main : Program () () ()
main =
    Platform.worker
        { init =
            \\_ ->
                let
                    _ =
                        logAll
""" + "\n".join("                            %s %s" % ("[" if i == 0 else ",", e) for i, e in enumerate(items)) + """
                            ]
                in
                ( (), Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
""")


# CASES

FUZZ_LOCK = threading.Lock()                                             # fuzz.MEMBERS / fuzz.JS64 are module globals


def case_fuzz(seed):
    with FUZZ_LOCK:
        fuzz.MEMBERS, fuzz.JS64 = True, False
        src, expected = fuzz.program(seed, JSA_TYPES)
    return src, ['r: "%s"' % e for e in expected]


def case_fuzz64(seed):
    """JS-b: the sized fuzz for Int64 (within 2^53) and Word64 (full range), with operators (fuzz.JS64)"""
    with FUZZ_LOCK:
        fuzz.MEMBERS, fuzz.JS64 = False, True
        try:
            src, expected = fuzz.program(seed, ["Int64", "Word64"])
        finally:
            fuzz.JS64 = False
    return src, ['r: "%s"' % e for e in expected]


def f32_lit(v):
    if v != v: return "(0 / 0)"
    if np.isinf(v): return "(1 / 0)" if v > 0 else "(-1 / 0)"
    s = repr(float(v)).replace("e+", "e")
    return "(%s)" % s if s.startswith("-") else s


def case_f32print(k, n=1500):
    rng = random.Random(1000 + k)
    vals = []
    if k == 1:                                                           # the specials and every power of two of the float range
        vals += [np.float32(x) for x in (0.0, -0.0, 1.0, -1.0, 0.1, 1 / 3, 3.4028234663852886e38, 1.401298464324817e-45, 1.1754943508222875e-38,
                                         16777216.0, 16777217.0, 1e21, 1e-7, 123456789.0)]
        vals += [np.float32(2.0 ** e) for e in range(-149, 128)]
    while len(vals) < n:
        vals.append(np.frombuffer(struct.pack("<I", rng.getrandbits(32)), dtype=np.float32)[0])
    items = ["Float32.toString (Float32.fromFloat %s)" % f32_lit(v) for v in vals]
    return worker(["import Float32 exposing (Float32)"], [], items), ['r: "%s"' % BY_NAME["Float32"].tostr(v) for v in vals]


def case_edge():
    items, imports = [], []
    for M in JSA_TYPES[:-1]:
        imports.append("import %s exposing (%s)" % (M, M))
        f = lambda n: "(%s.fromInt (%d))" % (M, n)
        mn, mx = "%s.minValue" % M, "%s.maxValue" % M
        s = lambda e: "%s.toString %s" % (M, e)
        items += [s(mn), s(mx),
                  s("(%s.idiv %s %s)" % (M, mn, f(-1))), s("(%s.idiv %s %s)" % (M, mx, f(0))), s("(%s.idiv %s %s)" % (M, f(-7), f(2))),
                  s("(%s.mod %s %s)" % (M, f(0), mx)), s("(%s.rem %s %s)" % (M, f(0), mx)),
                  s("(%s.mod %s %s)" % (M, f(-1), mn)), s("(%s.rem %s %s)" % (M, f(-1), mn)),
                  s("(%s.mod %s %s)" % (M, f(3), f(-7))), s("(%s.rem %s %s)" % (M, f(3), f(-7))),
                  s("(%s.mod %s %s)" % (M, f(-3), f(7))), s("(%s.rem %s %s)" % (M, f(-3), f(7))),
                  s("(%s.mul %s %s)" % (M, mx, mx)), s("(%s.mul %s %s)" % (M, mn, f(-1))), s("(%s.add %s %s)" % (M, mx, f(1))),
                  s("(%s.sub %s %s)" % (M, mn, f(1))),
                  s("(%s.pow %s %s)" % (M, f(3), f(40))), s("(%s.pow %s %s)" % (M, f(2), f(-1))), s("(%s.pow %s %s)" % (M, f(-1), f(-3))),
                  s("(%s.pow %s %s)" % (M, f(1), f(-5))), s("(%s.pow %s %s)" % (M, f(0), f(0))), s("(%s.pow %s %s)" % (M, f(7), mx)),
                  s("(%s.neg %s)" % (M, mn)), s("(%s.abs %s)" % (M, mn)), s("(%s.neg %s)" % (M, f(1))),
                  s("(%s.shiftLeftBy (-1) %s)" % (M, f(1))), s("(%s.shiftLeftBy 33 %s)" % (M, f(3))), s("(%s.shiftLeftBy 7 %s)" % (M, mx)),
                  s("(%s.shiftRightBy 1 %s)" % (M, mn)), s("(%s.shiftRightBy 100 %s)" % (M, mn)), s("(%s.shiftRightBy (-1) %s)" % (M, mx)),
                  "String.fromInt (%s.popCount %s)" % (M, mn), "String.fromInt (%s.popCount %s)" % (M, f(-1)),
                  *["String.fromInt (%s.%s %s)" % (M, op, v) for op in ("countLeadingZeros", "countTrailingZeros")
                    for v in (mn, mx, f(0), f(1), f(-1), f(40), f(2 ** 31))],
                  s("(%s.complement %s)" % (M, f(0))), s("(%s.and %s %s)" % (M, f(-1), f(0x5A5A5A5A))),
                  s("(%s.or %s %s)" % (M, mn, f(5))), s("(%s.xor %s %s)" % (M, mx, f(-1))),
                  s(f(2 ** 40 + 3)), s(f(-(2 ** 40) - 3)), s(f(-1)), s(f(300)), s(f(65537)), s(f(2 ** 31)), s(f(2 ** 32 - 1)),
                  "String.fromInt (%s.toInt %s)" % (M, mx), "String.fromInt (%s.toInt %s)" % (M, mn),
                  "Debug.toString (%s.compare %s %s)" % (M, mn, mx), "Debug.toString (%s.compare %s %s)" % (M, mx, mx)]
        for t in ["128", "-129", "-128", "255", "256", "-1", "+5", "abc", "", "4294967295", "4294967296", "2147483648", "-2147483649",
                  "99999999999999999999"]:
            items.append("Maybe.withDefault \"Nothing\" (Maybe.map %s.toString (%s.fromString %s))" % (M, M, json.dumps(t)))
    imports.append("import Float32 exposing (Float32)")
    g = lambda x: "(Float32.fromFloat %s)" % x
    s = lambda e: "Float32.toString %s" % e
    items += [s(g("1e40")), s(g("(-1e40)")), s(g("1e-46")), s(g("0.1")), s(g("16777217")), s("(Float32.fromInt 16777217)"),
              s("(Float32.fromInt 123456789)"), s("(Float32.div %s %s)" % (g("1"), g("0"))), s("(Float32.div %s %s)" % (g("0"), g("0"))),
              s("(Float32.neg %s)" % g("0")), s("(Float32.abs (Float32.neg %s))" % g("0")), s("(Float32.abs %s)" % g("(-2.5)")),
              s(g("3.4028234663852886e38")), s(g("1.401298464324817e-45")), s("(Float32.div %s %s)" % (g("1"), g("3"))),
              s("(Float32.pow %s %s)" % (g("2"), g("0.5"))), s("(Float32.pow %s %s)" % (g("10"), g("38.6"))),
              s("(Float32.mul %s %s)" % (g("1.0e20"), g("1.0e20"))), s("(Float32.sub %s %s)" % (g("0.3"), g("0.1"))),
              s("(Float32.add %s %s)" % (g("0.1"), g("0.2"))),
              "String.fromFloat (Float32.toFloat %s)" % g("0.1"), "String.fromFloat (Float32.toFloat (Float32.fromInt 16777217))",
              "Debug.toString (Float32.compare %s %s)" % (g("(0 / 0)"), g("1")), "Debug.toString (Float32.compare %s %s)" % (g("1"), g("2")),
              "Maybe.withDefault \"Nothing\" (Maybe.map Float32.toString (Float32.fromString \"3.4e39\"))",
              "Maybe.withDefault \"Nothing\" (Maybe.map Float32.toString (Float32.fromString \"0.1\"))",
              "Maybe.withDefault \"Nothing\" (Maybe.map Float32.toString (Float32.fromString \"x\"))"]
    defs = []
    return worker(imports, defs, items), None


def case_vfuzz(seed, wide):
    """JS-c2: the sized fuzz with every value stored in a typed Vector (fuzz.VECTOR); `wide`: Int64/Word64 (JS64), else Int8 .. Float32"""
    with FUZZ_LOCK:
        fuzz.MEMBERS, fuzz.JS64, fuzz.VECTOR = not wide, wide, True
        try:
            src, expected = fuzz.program(seed, ["Int64", "Word64"] if wide else JSA_TYPES)
        finally:
            fuzz.MEMBERS, fuzz.JS64, fuzz.VECTOR = False, False, False
    return src, ['r: "%s"' % e.replace('"', '\\"') for e in expected]


def case_known_debug_float32():
    return worker(["import Float32 exposing (Float32)"], [], ["Debug.toString (Float32.fromFloat 0.1)"]), None


# RUNNING

def build_run(elm, home, work, kind):
    """build to `x.js` or `x.c` and run it: (ok, stdout or the error text)"""
    env = dict(os.environ, FIRMIANA_HOME=home, ELM_HOME=home)
    out = "x.js" if kind == "js" else "x.c"
    main = fmnsource.main_of(os.listdir(os.path.join(work, "src")))     # fix/elm-strict
    p = subprocess.run([elm, "make", "src/" + main, "--output=" + out], cwd=work, env=env, capture_output=True, text=True)
    if p.returncode != 0: return False, (p.stdout + p.stderr)[-800:]
    if kind == "js":
        r = subprocess.run(["node", RUNJS, out, "Main"], cwd=work, capture_output=True, text=True, timeout=120)
    else:
        b = subprocess.run([os.environ.get("CC", "gcc"), "-std=c99", "-w", "-ffp-contract=off", "-O1", out, "-o", "x", "-lm"],
                           cwd=work, capture_output=True, text=True)
        if b.returncode != 0: return False, "cc: " + b.stderr[-800:]
        r = subprocess.run(["./x"], cwd=work, capture_output=True, text=True, timeout=120)
    if r.returncode != 0: return False, "exit %d: %s" % (r.returncode, (r.stdout + r.stderr)[-800:])
    return True, r.stdout


def run_case(name, make, elm, home, tmp, keep):
    src, model = make()
    work = tempfile.mkdtemp(prefix="jsc-%s-" % name, dir=tmp)
    os.makedirs(os.path.join(work, "src"))
    files = fmnsource.rename(src if isinstance(src, dict) else {"Main.elm": src})     # JS-d1: several modules; fix/elm-strict: .fmn
    for f, text in files.items():
        open(os.path.join(work, "src", f), "w").write(text)
    json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
               "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
               "test-dependencies": {"direct": {}, "indirect": {}}}, open(os.path.join(work, "elm.json"), "w"))
    jok, js = build_run(elm, home, work, "js")
    cok, c = build_run(elm, home, work, "c")
    note = ""
    if not jok: status, note = "JS-REFUSED", js
    elif not cok: status, note = "C-REFUSED", c
    elif js == c:
        status = "SAME"
        if name in KNOWN: note = "listed in KNOWN but now equal: remove the entry"
    else:
        status = "KNOWN" if name in KNOWN else "DIFF"
        jl, cl = js.splitlines(), c.splitlines()
        bad = [(i + 1, a, b) for i, (a, b) in enumerate(zip(jl, cl)) if a != b][:3]
        note = KNOWN.get(name, "") + (" | " if name in KNOWN else "") + "%d/%d lines; first (line, js, c): %r" % (len(jl), len(cl), bad)
    if cok and model is not None and c.splitlines() != model:
        bad = [(i + 1, a, b) for i, (a, b) in enumerate(zip(c.splitlines(), model)) if a != b][:3]
        note += " | C differs from the model: %r" % bad
        if status in ("SAME", "KNOWN"): status = "DIFF"
    if status in ("SAME", "KNOWN") and not keep: shutil.rmtree(work, ignore_errors=True)
    elif status not in ("SAME", "KNOWN"): note += " | kept: " + work
    return name, status, note


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--seeds", type=int, default=40)
    ap.add_argument("--seeds64", type=int, default=40, help="JS-b: Int64/Word64 fuzz programs (fuzz64-*)")
    ap.add_argument("--vseeds", type=int, default=10, help="JS-c2: sized fuzz programs over typed vectors (vfuzz-*, vfuzz64-*)")
    ap.add_argument("--f32", type=int, default=4, help="number of Float32 printing programs (1500 values each)")
    ap.add_argument("--only", help="comma separated case names")
    ap.add_argument("-j", type=int, default=2)
    ap.add_argument("--keep", action="store_true")
    a = ap.parse_args()
    elm = os.path.abspath(a.elm)
    cases = [("fuzz-%d" % s, (lambda s=s: case_fuzz(s))) for s in range(1, a.seeds + 1)]
    cases += [("f32print-%d" % k, (lambda k=k: case_f32print(k))) for k in range(1, a.f32 + 1)]
    cases += [("edge", case_edge), ("known-debug-float32", case_known_debug_float32)]
    cases += jsd1.cases()
    cases += jsd2.cases()
    cases += jsd3.cases()
    cases += [("fuzz64-%d" % s, (lambda s=s: case_fuzz64(2000 + s))) for s in range(1, a.seeds64 + 1)]
    cases += jsb.cases()
    cases += jsc2.cases()
    cases += [("vfuzz-%d" % s, (lambda s=s: case_vfuzz(3000 + s, False))) for s in range(1, a.vseeds + 1)]
    cases += [("vfuzz64-%d" % s, (lambda s=s: case_vfuzz(4000 + s, True))) for s in range(1, a.vseeds + 1)]
    if a.only:
        want = set(a.only.split(","))
        cases = [c for c in cases if c[0] in want]
    tmp = tempfile.mkdtemp(prefix="jsc-", dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    home = os.path.join(tmp, "home")
    shutil.copytree(os.path.join(root(), "elm-home-difftest", "0.19.3"), os.path.join(home, "0.19.3"), copy_function=shutil.copy2)
    counts = {}
    wh = workerhome.Homes(home)
    try:
        with cf.ThreadPoolExecutor(a.j) as ex:
            futs = [ex.submit(wh.wrap(jsb.SPECIAL[n] if n in jsb.SPECIAL else run_case), n, mk, elm, home, tmp, a.keep) for n, mk in cases]
            for f in futs:
                name, status, note = f.result()
                counts[status] = counts.get(status, 0) + 1
                print("%-12s %s%s" % (status, name, ("  " + note) if note else ""), flush=True)
    finally:
        wh.cleanup()
        if not a.keep: shutil.rmtree(home, ignore_errors=True)
    bad = sum(counts.get(k, 0) for k in ("DIFF", "JS-REFUSED", "C-REFUSED"))
    print("jsc: %d cases, %d same, %d known, %d differ, %d js-refused, %d c-refused"
          % (len(cases), counts.get("SAME", 0), counts.get("KNOWN", 0), counts.get("DIFF", 0), counts.get("JS-REFUSED", 0), counts.get("C-REFUSED", 0)))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
