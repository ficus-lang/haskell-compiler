#!/usr/bin/env python3
"""fuzz.py -- random differential test of the sized integers and Float32 against the Python model (sizedmodel.py).
One program per seed: random expression trees (depth <= 3) over every type, compiled with --output=x.c, run, compared line by line.
  python3 firmiana-tests/sized/fuzz.py --elm bin/elmficN1 --seeds 200 [--first 1] [-j 2] [--cc gcc|clang] [--keep]
Exit status 1 when any seed differs (the program and both outputs of the first failing seeds are kept in the scratch directory)."""
import argparse, concurrent.futures as cf, json, os, random, shutil, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.append(os.path.dirname(HERE))
import workerhome   # noqa: E402  GATES-speed: one ELM_HOME per worker thread
from sizedmodel import *

def root():
    d = HERE
    while d != os.path.dirname(d):
        if os.path.isdir(os.path.join(d, "elm-home-difftest")) and os.path.isdir(os.path.join(d, "bin")): return d
        d = os.path.dirname(d)
    sys.exit("workspace root not found")
ROOT = root()

def wrap64(x):
    x &= (1 << 64) - 1
    return x - (1 << 64) if x >= (1 << 63) else x

def lit(t, v):
    v = t.toint(v) if not t.isfloat else v
    return str(v) if v >= 0 else "(%d)" % v

# MEMBERS (JS-a, firmiana-tests/jsc): the operations are written as the type's members and functions called by name (`Word8.add a b`,
# `Word8.compare`), literals through `fromInt`, and `Int` stays below 2^53: no operator, `compare` or `max` at a sized type, which the
# JavaScript output cannot compile before the elaboration of slice JS-d. Off by default (the C gate's programs are unchanged).
MEMBERS = False

# JS64 (JS-b, firmiana-tests/jsc fuzz64-*): the JavaScript leg of Int64 and Word64, written with operators (elaborated by JS-d).
# Word64 is a BigInt there and covers the full range; Int64 is an Int (a Number), exact only within 2^53, so every Int64 value and
# every intermediate result stays within 2^53, there is no `^` (Math.pow) and no `modBy`/`remainderBy` by 0 (Elm's JavaScript
# crashes or gives NaN), `//` only below 2^31 (Elm's JavaScript `//` truncates to 32 bits), and no Int arithmetic beyond 2^53 in
# `conv` for either type (a Word64 is read through `toInt`). An expression that breaks a rule is generated again.
JS64 = False
LIM53 = 1 << 53

# VECTOR (JS-c2, firmiana-tests/jsc vfuzz-*): every value of a type is stored in a `Vector` of the type (fromList, push, set, swap,
# append) and read back (get, toList of a map, foldr, sort for the integer types), then the vector is shown with Debug.toString:
# the JavaScript leg over the typed element kinds. Off by default (the C gate's programs are unchanged).
VECTOR = False

INT64 = Int("Int64", 64, True)                                               # the model of Int64 = Int on C (wraps at 64 bits)

class Retry(Exception):
    pass

def js64_int(t):
    return JS64 and t.name == "Int64"

def check53(*vs):
    if any(abs(v) > LIM53 for v in vs): raise Retry()

def gen_int(rng, t, depth, vars):
    if not JS64: return gen_int1(rng, t, depth, vars)
    for _ in range(200):
        try:
            e, v = gen_int1(rng, t, depth, vars)
            if t.name == "Int64": check53(v)
            return e, v
        except Retry:
            pass
    return rng.choice([(n, v) for n, v in vars])

def word64_lit(t, v):
    # (JS64) a Word64 literal at its type (elaborated, exact): one above 2^63 - 1 is not a literal, so its complement is written
    return lit(t, v) if v < 1 << 63 else "(Word64.complement %d)" % ((1 << 64) - 1 - v)

def gen_int1(rng, t, depth, vars):
    M = t.name
    if depth == 0 or rng.random() < 0.2:
        if rng.random() < 0.55:
            n, v = rng.choice(vars); return n, v
        v = rng.choice([rng.choice(boundary(t)), t.wrap(rng.getrandbits(64))])
        if JS64 and t.name == "Word64": return word64_lit(t, v), v
        if js64_int(t): check53(v)
        if t.name == "Word64" and v >= 1 << 63: v = v >> 1                   # a literal is an Int
        return ("(%s.fromInt %s)" % (M, lit(t, v)) if MEMBERS else lit(t, v)), v
    sub = lambda: gen_int(rng, t, depth - 1, vars)
    if MEMBERS: return gen_int_members(rng, t, sub)
    op = rng.choice(["add", "sub", "mul", "pow", "idiv", "mod", "rem", "and", "or", "xor", "neg", "abs", "not", "shl", "shr", "if", "max", "min", "conv", "pop", "clz", "ctz", "cmpn"])
    if js64_int(t) and op == "pow": raise Retry()
    if op in ("add", "sub", "mul", "idiv"):
        (a, x), (b, y) = sub(), sub()
        if js64_int(t):
            if op == "idiv":
                if abs(x) >= 1 << 31 or abs(y) >= 1 << 31: raise Retry()
            else: check53({"add": x + y, "sub": x - y, "mul": x * y}[op])
        sym = {"add": "+", "sub": "-", "mul": "*", "idiv": "//"}[op]
        return "(%s %s %s)" % (a, sym, b), getattr(t, op)(x, y)
    if op == "pow":
        (a, x), (b, y) = sub(), sub()
        return "(%s ^ %s)" % (a, b), t.pow(x, y)
    if op in ("mod", "rem"):
        (a, x), (b, y) = sub(), sub()
        if js64_int(t) and x == 0: raise Retry()
        return "(%s %s %s)" % ("modBy" if op == "mod" else "remainderBy", a, b), getattr(t, op)(x, y)
    if op in ("and", "or", "xor"):
        (a, x), (b, y) = sub(), sub()
        return "(%s.%s %s %s)" % (M, op, a, b), getattr(t, op + "_" if op != "xor" else "xor")(x, y)
    if op == "neg": a, x = sub(); return "(negate %s)" % a, t.neg(x)
    if op == "abs": a, x = sub(); return "(abs %s)" % a, t.abs(x)
    if op == "not": a, x = sub(); return "(%s.complement %s)" % (M, a), t.complement(x)
    if op in ("shl", "shr"):
        a, x = sub(); n = rng.randint(-3, t.bits + 5)
        return "(%s.%s (%d) %s)" % (M, "shiftLeftBy" if op == "shl" else "shiftRightBy", n, a), (t.shl if op == "shl" else t.shr)(n, x)
    if op in ("max", "min"):
        (a, x), (b, y) = sub(), sub()
        return "(%s %s %s)" % (op, a, b), (max if op == "max" else min)(x, y)
    if op == "conv":                                                         # through Int: toInt, an Int operation (wraps at 64 bits), fromInt
        a, x = sub(); k = rng.choice([1, 3, 255, 65537, 1 << 40, -7]); w = t.toint(x)
        if JS64: check53(w, w * k + 1)
        return "(%s.fromInt (%s.toInt %s * %d + 1))" % (M, M, a, k), t.fromint(wrap64(w * k + 1))
    if op == "pop":
        a, x = sub()
        return "(%s.fromInt (%s.popCount %s))" % (M, M, a), t.fromint(t.popcount(x))
    if op in ("clz", "ctz"):
        a, x = sub()
        return "(%s.fromInt (%s.%s %s))" % (M, M, "countLeadingZeros" if op == "clz" else "countTrailingZeros", a), t.fromint(getattr(t, op)(x))
    if op == "cmpn":                                                         # a comparison chooses between two values
        (a, x), (b, y), (c, z), (d, w) = sub(), sub(), sub(), sub()
        cmp = rng.choice(["<", "<=", ">", ">=", "==", "/="])
        res = {"<": x < y, "<=": x <= y, ">": x > y, ">=": x >= y, "==": x == y, "/=": x != y}[cmp]
        return "(if id%s %s %s %s then %s else %s)" % (M, a, cmp, b, c, d), z if res else w
    # if: on the order of two values
    (a, x), (b, y), (c, z) = sub(), sub(), sub()
    return "(if compare (id%s %s) %s == LT then %s else %s)" % (M, a, b, c, b), z if x < y else y

def gen_int_members(rng, t, sub):
    M = t.name
    op = rng.choice(["add", "sub", "mul", "pow", "idiv", "mod", "rem", "and", "or", "xor", "neg", "abs", "not", "shl", "shr", "if", "max", "min", "conv", "pop", "clz", "ctz", "cmpn"])
    if op in ("add", "sub", "mul", "pow", "idiv", "mod", "rem"):               # `mod m x` is `modBy m x`, `rem m x` is `remainderBy m x`
        (a, x), (b, y) = sub(), sub()
        return "(%s.%s %s %s)" % (M, op, a, b), getattr(t, op)(x, y)
    if op in ("and", "or", "xor"):
        (a, x), (b, y) = sub(), sub()
        return "(%s.%s %s %s)" % (M, op, a, b), getattr(t, op + "_" if op != "xor" else "xor")(x, y)
    if op in ("neg", "abs"): a, x = sub(); return "(%s.%s %s)" % (M, op, a), getattr(t, op)(x)
    if op == "not": a, x = sub(); return "(%s.complement %s)" % (M, a), t.complement(x)
    if op in ("shl", "shr"):
        a, x = sub(); n = rng.randint(-3, t.bits + 5)
        return "(%s.%s (%d) %s)" % (M, "shiftLeftBy" if op == "shl" else "shiftRightBy", n, a), (t.shl if op == "shl" else t.shr)(n, x)
    if op in ("max", "min"):                                                 # Basics.max a b = if a > b then a else b
        (a, x), (b, y) = sub(), sub()
        return "(if %s.compare %s %s == %s then %s else %s)" % (M, a, b, "GT" if op == "max" else "LT", a, b), (max if op == "max" else min)(x, y)
    if op == "conv":                                                         # through Int, below 2^53 (Int is a double on JavaScript)
        a, x = sub(); k = rng.choice([1, 3, 255, 65537, -7]); w = t.toint(x)
        return "(%s.fromInt (%s.toInt %s * %d + 1))" % (M, M, a, k), t.fromint(wrap64(w * k + 1))
    if op == "pop":
        a, x = sub()
        return "(%s.fromInt (%s.popCount %s))" % (M, M, a), t.fromint(t.popcount(x))
    if op in ("clz", "ctz"):
        a, x = sub()
        return "(%s.fromInt (%s.%s %s))" % (M, M, "countLeadingZeros" if op == "clz" else "countTrailingZeros", a), t.fromint(getattr(t, op)(x))
    if op == "cmpn":
        (a, x), (b, y), (c, z), (d, w) = sub(), sub(), sub(), sub()
        cmp = rng.choice(["<", "<=", ">", ">=", "==", "/="])
        res = {"<": x < y, "<=": x <= y, ">": x > y, ">=": x >= y, "==": x == y, "/=": x != y}[cmp]
        test = {"<": "== LT", "<=": "/= GT", ">": "== GT", ">=": "/= LT", "==": "== EQ", "/=": "/= EQ"}[cmp]
        return "(if %s.compare (id%s %s) %s %s then %s else %s)" % (M, M, a, b, test, c, d), z if res else w
    (a, x), (b, y), (c, z) = sub(), sub(), sub()
    return "(if %s.compare (id%s %s) %s == LT then %s else %s)" % (M, M, a, b, c, b), z if x < y else y

def gen_f32(rng, depth, vars):
    t = BY_NAME["Float32"]
    if depth == 0 or rng.random() < 0.2:
        if rng.random() < 0.6:
            n, v = rng.choice(vars); return n, v
        v = rng.choice([np.float32(rng.choice([0.1, 0.5, 1.0, 3.0, 100.0, 1e10, 1e-10, 16777216.0, 3.4e38])),
                        np.float32(rng.uniform(-1000, 1000))])
        return "(Float32.fromFloat %s)" % repr(float(v)).replace("e+", "e"), v
    sub = lambda: gen_f32(rng, depth - 1, vars)
    op = rng.choice(["add", "sub", "mul", "div", "neg", "abs", "conv", "int"])
    if MEMBERS:
        if op in ("add", "sub", "mul", "div"):
            (a, x), (b, y) = sub(), sub()
            return "(Float32.%s %s %s)" % (op, a, b), getattr(t, op)(x, y)
        if op in ("neg", "abs"): a, x = sub(); return "(Float32.%s %s)" % (op, a), getattr(t, op)(x)
        if op == "int":
            n = rng.choice([1, 7, -3, 16777217, 123456789]); a, x = sub()
            return "(Float32.add %s (Float32.fromInt (%d)))" % (a, n), t.add(x, t.fromint(n))
    if op in ("add", "sub", "mul", "div"):
        (a, x), (b, y) = sub(), sub()
        sym = {"add": "+", "sub": "-", "mul": "*", "div": "/"}[op]
        return "(%s %s %s)" % (a, sym, b), getattr(t, op)(x, y)
    if op == "neg": a, x = sub(); return "(negate %s)" % a, t.neg(x)
    if op == "abs": a, x = sub(); return "(abs %s)" % a, t.abs(x)
    if op == "conv": a, x = sub(); return "(Float32.fromFloat (Float32.toFloat %s * 3.0))" % a, f32(float(x) * 3.0)
    n = rng.choice([1, 7, -3, 16777217, 123456789])
    a, x = sub()
    return "(%s + Float32.fromInt %d)" % (a, n), t.add(x, t.fromint(n))

def program(seed, types=None):
    """the program of a seed and its expected lines; `types`: the type names to cover (default all)"""
    rng = random.Random(seed)
    lines_elm, expected, defs, imports = [], [], [], []
    # (JS-b) Int64 (an Int) only when asked for: the C gate's programs (types None) stay as they were
    extra = [INT64] if types is not None and "Int64" in types else []
    if VECTOR: imports.append("import Vector exposing (Vector)")
    for t in [t for t in INTS + extra + [BY_NAME["Float32"]] if types is None or t.name in types]:
        M = t.name
        imports.append("import %s exposing (%s)" % (M, M))
        defs.append("id%s : %s -> %s\nid%s x =\n    x\n" % (M, M, M, M))
        vars = []
        for i in range(4):
            if t.isfloat:
                v = rng.choice(fvals()[:21] + [np.float32(rng.uniform(-100, 100))])
                lit_s = "(0 / 0)" if v != v else "(1 / 0)" if np.isinf(v) and v > 0 else "(-1 / 0)" if np.isinf(v) else repr(float(v)).replace("e+", "e")
                defs.append("v%s%d : %s\nv%s%d =\n    %s.fromFloat %s\n" % (M, i, M, M, i, M, lit_s))
                if v == v: vars.append(("v%s%d" % (M, i), v))
            elif JS64:
                v = rng.choice([x for x in boundary(t) if t.name != "Int64" or abs(x) <= LIM53] + [t.wrap(rng.getrandbits(64 if t.name == "Word64" else 53))])
                defs.append("v%s%d : %s\nv%s%d =\n    %s\n" % (M, i, M, M, i, word64_lit(t, v) if t.name == "Word64" else lit(t, v)))
                vars.append(("v%s%d" % (M, i), v))
            else:
                v = rng.choice([rng.choice(boundary(t)), t.wrap(rng.getrandbits(64))])
                defs.append("v%s%d : %s\nv%s%d =\n    %s.fromInt %s\n" % (M, i, M, M, i, M, lit(t, v)))
                vars.append(("v%s%d" % (M, i), v))
        vexprs = []
        for k in range(14):
            e, v = gen_f32(rng, 3, vars) if t.isfloat else gen_int(rng, t, 3, vars)
            if VECTOR: vexprs.append((e, v)); continue
            lines_elm.append("%s.toString %s" % (M, e))
            expected.append(t.tostr(v))
        if VECTOR:
            vector_lines(t, M, vexprs, vars, defs, lines_elm, expected)
    src = "module Main exposing (main)\n\n" + "\n".join(imports) + "\n\n\n" + "\n\n".join(defs) + """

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
""" + "\n".join("                            %s %s" % ("[" if i == 0 else ",", e) for i, e in enumerate(lines_elm)) + """
                            ]
                in
                ( (), Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""
    return src, expected

def vector_lines(t, M, vexprs, vars, defs, lines_elm, expected):
    """(VECTOR) the values in a vector `vec<M>`: the first 5 by fromList, the rest pushed, element 2 set to itself, two swaps that
    cancel, then appended to an empty vector; read back by get, toList of a map, foldr and (integers) sort"""
    vs = [v for _, v in vexprs]
    first = " ".join(["(Vector.fromList [ %s ])" % ", ".join(e for e, _ in vexprs[:5])])
    pushes = "".join(" |> Vector.push %s" % e for e, _ in vexprs[5:])
    defs.append("vec%s : Vector %s\nvec%s =\n    Vector.append Vector.empty (%s%s |> Vector.set 2 %s |> Vector.swap 0 13 |> Vector.swap 13 0)\n"
                % (M, M, M, first, pushes, vexprs[2][0]))
    v0 = vars[0][0]
    for k in range(len(vs)):
        lines_elm.append("%s.toString (Maybe.withDefault %s (Vector.get %d vec%s))" % (M, v0, k, M))
        expected.append(t.tostr(vs[k]))
    lines_elm.append("String.join \",\" (Vector.toList (Vector.map %s.toString vec%s))" % (M, M))
    expected.append(",".join(t.tostr(v) for v in vs))
    lines_elm.append("String.join \",\" (Vector.foldr (\\x acc -> %s.toString x :: acc) [] (Vector.map identity vec%s))" % (M, M))
    expected.append(",".join(t.tostr(v) for v in vs))
    if not t.isfloat:
        lines_elm.append("String.join \",\" (List.map %s.toString (Vector.toList (Vector.sort vec%s)))" % (M, M))
        expected.append(",".join(t.tostr(v) for v in sorted(vs)))
    lines_elm.append("Debug.toString vec%s" % M)
    expected.append("Vector.fromList [" + ",".join(t.tostr(v) for v in vs) + "]")


def run_seed(seed, elm, home, cc, keep):
    src, expected = program(seed)
    work = tempfile.mkdtemp(prefix="szfuzz-", dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    try:
        os.makedirs(os.path.join(work, "src"))
        open(os.path.join(work, "src", "Main.fmn"), "w").write(src)
        json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
                   "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}}, "test-dependencies": {"direct": {}, "indirect": {}}},
                  open(os.path.join(work, "elm.json"), "w"))
        env = dict(os.environ, ELM_HOME=home)
        p = subprocess.run([elm, "make", "src/Main.fmn", "--output=x.c", "--no-rc"], cwd=work, env=env, capture_output=True, text=True)
        if p.returncode != 0: return seed, "compile failed: " + (p.stdout + p.stderr)[-600:], work
        b = subprocess.run([cc, "-std=c99", "-w", "-ffp-contract=off", "-O1", "-I", os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", "..", "targets", "c"), "x.c", "-o", "x", "-lm"], cwd=work, capture_output=True, text=True)
        if b.returncode != 0: return seed, "cc failed: " + b.stderr[-600:], work
        r = subprocess.run(["./x"], cwd=work, capture_output=True, text=True, timeout=60)
        got = [l[4:-1] for l in r.stdout.splitlines()]
        want = expected
        if got != want:
            bad = [(i, g, w) for i, (g, w) in enumerate(zip(got, want)) if g != w][:3]
            return seed, "output differs (%d lines got, %d expected), first: %r" % (len(got), len(want), bad), work
        return seed, None, work
    finally:
        pass

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--seeds", type=int, default=200); ap.add_argument("--first", type=int, default=1)
    ap.add_argument("-j", type=int, default=2); ap.add_argument("--cc", default="gcc"); ap.add_argument("--keep", action="store_true")
    ap.add_argument("--print", type=int, help="print the program of this seed and exit")
    a = ap.parse_args()
    if a.print is not None:
        print(program(a.print)[0]); return
    elm = os.path.abspath(a.elm)
    home = tempfile.mkdtemp(prefix="szfuzz-home-", dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    shutil.copytree(os.path.join(ROOT, "elm-home-difftest", "0.19.3"), os.path.join(home, "0.19.3"), copy_function=shutil.copy2)
    fails = 0
    wh = workerhome.Homes(home)
    try:
        with cf.ThreadPoolExecutor(a.j) as ex:
            futs = [ex.submit(wh.wrap(run_seed), s, elm, home, a.cc, a.keep) for s in range(a.first, a.first + a.seeds)]
            for f in futs:
                seed, err, work = f.result()
                if err: fails += 1; print("seed %d: %s\n  kept: %s" % (seed, err, work)); 
                else:
                    if not a.keep: shutil.rmtree(work, ignore_errors=True)
        print("%d seeds, %d differ" % (a.seeds, fails))
    finally:
        wh.cleanup()
        shutil.rmtree(home, ignore_errors=True)
    sys.exit(1 if fails else 0)

if __name__ == "__main__":
    main()
