#!/usr/bin/env python3
"""depth.py -- RANGE-3 review (S1): how deep a recursion through a loop over a range gets before the stack ends, with the guard on and off:
WASM under wasmtime's default stack, and native. Two programs:
  far   the loop calls a function that comes back to the same loop (C17CallBack): it must get no fast loop (Firmiana.Mono.Reenter)
  near  a recursive function with a guarded loop of its own at each level (the C compiler may inline it, frame and all)
The levels must be equal (within 2%: the search stops at 1%) on WASM, gcc -O0 and TinyC; gcc -O2 and clang -O2 are a report.
  python3 depth.py --elm BIN --elm-home DIR [--quick]     (--quick: without gcc -O2 and clang -O2, and no search where the C is the same)"""
import argparse, json, os, re, subprocess, tempfile
import run as R
HERE = os.path.dirname(os.path.abspath(__file__))
ap = argparse.ArgumentParser(); ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--quick", action="store_true"); a = ap.parse_args()
B = os.path.abspath(a.elm); HOME = os.path.abspath(a.elm_home)
tmp = tempfile.TemporaryDirectory(prefix="range3r-depth-"); os.chdir(tmp.name); os.mkdir("src"); json.dump(R.ELM_JSON, open("elm.json", "w"))
src = open(os.path.join(HERE, "cases", "C17CallBack.fmn")).read()
NEAR = r"""near : Int -> Vector Int -> Int
near d v =
    if d <= 0 then
        1

    else
        (0 .. Vector.length v - 1 |> Iter.foldl (\i s -> s + Maybe.withDefault 50 (Vector.get i v)) 0) + 3 * near (d - 1) v


report :"""
GUARDS = {"far": 0, "near": 1}
bad = 0


def put(shape, n): open("src/Main.fmn", "w").write(re.sub(r"report _ =\n.*?\n    \]\n", "report _ =\n    [ show \"%s\" (%s %d (vec 3))\n    ]\n" % (shape, shape, n), src.replace("\nreport :", "\n" + NEAR, 1), flags=re.S))


def comp(g, out, *f):
    subprocess.run(R.cap(120) + [B, "make", "src/Main.fmn", "--output=" + out, "--rc", *f], env=dict(os.environ, ELM_HOME=HOME, FIRMIANA_NO_RANGEGUARD=g), capture_output=True, check=True)


def bis(ok, lo, hi):
    while hi - lo > max(1, lo // 100):
        m = (lo + hi) // 2
        if ok(m): lo = m
        else: hi = m
    return lo


def result(shape, what, on, off, must):
    global bad
    fail = must and abs(on - off) > max(2, off // 50); bad += bool(fail)
    print("%s %-4s %-10s deepest recursion with the guard %d, without %d" % ("FAIL" if fail else "ok  ", shape, what, on, off), flush=True)


for shape in GUARDS:
    def wasm(n): put(shape, n); comp(g, "m.wasm", "--target=wasm"); return subprocess.run(R.cap(60) + ["wasmtime", "m.wasm"], capture_output=True).returncode == 0
    c = {}
    for g in "01":
        put(shape, 7777777); comp(g, "n.c"); c[g] = open("n.c").read(); assert "INT64_C(7777777)" in c[g]
        c[g] = "#include <stdlib.h>\n" + c[g].replace("INT64_C(7777777)", '((int64_t)atoll(getenv("DEPTH")))')
    n = c["0"].count("  if (__builtin_expect(rg_fast, 1)) {")
    if n != GUARDS[shape]: bad += 1; print("FAIL %s: %d fast loops, expected %d" % (shape, n, GUARDS[shape]))
    if a.quick and c["0"] == c["1"]: print("ok   %-4s the same C with the guard on and off" % shape); continue
    r = []
    if os.environ.get("WASI_SDK_PATH"):
        for g in "01": r.append(bis(wasm, 100, 12000))
        result(shape, "wasm", *r, True)
    else: print("skip %s wasm (WASI_SDK_PATH is not set)" % shape)
    for cc, o in ((("gcc", "-O2"), ("clang", "-O2")) if not a.quick else ()) + (("gcc", "-O0"), ("tcc", "")):
        r = []
        for g in "01":
            open("n2.c", "w").write(c[g]); subprocess.run(R.cap(120) + [x for x in [cc, "-std=gnu99", o, "-w", "n2.c", "-o", "n2", "-lm", "-lpthread"] if x], check=True)
            def native(n): return subprocess.run(R.cap(60) + ["./n2"], capture_output=True, env=dict(os.environ, DEPTH=str(n), FMN_STACK_MB="8")).returncode == 0
            r.append(bis(native, 10, 40000000))
        result(shape, (cc + " " + o).strip(), *r, o in ("-O0", ""))
print("range3r-depth: %d failed" % bad); raise SystemExit(1 if bad else 0)
