#!/usr/bin/env python3
"""W1 (docs/WASM-DESIGN.md section 4): do the library kernels recurse on data size on wasm32?

One small program per check (a Platform.worker that prints one Debug.log line), built native (`make --output=x.c` and gcc -O2, the big
stack: the reference; DEV-1: `--output=x` is a development build, and --optimize refuses Debug) and with --target=wasm, run under wasmtime with its default max-wasm-stack. Each check is SAME (wasm
output = native output), or STACK with the engine stack it needs (smallest max-wasm-stack that passes), or FAIL.
Expected STACK rows are listed in KNOWN with the reason; anything else is a failure.

  python3 firmiana-tests/w1depth/probe.py --elm BIN [--only a,b] [-j 4]
  env: WASI_SDK_PATH (required; without it SKIP), WASMTIME, ELM_HOME (elm/core and elm/json in the cache)
"""
import argparse, concurrent.futures as cf, json, os, re, shutil, subprocess, sys, tempfile

N = 100000          # list sizes: ten times the frames of wasmtime's default engine stack
JD = 500            # FMN_JSON_MAX_DEPTH on wasm (runtime/fmn_json.h, W1); the native reference has the big stack (1,000,000)

PRE = """module Main exposing (main)

import Array
import Dict
import Set
import Json.Decode as D
import Json.Encode as E


type L = Nil | Cons Int L


build : Int -> L -> L
build k acc = if k <= 0 then acc else build (k - 1) (Cons k acc)


xs : List Int
xs = List.range 1 %(n)d


nested : Int -> String
nested k = String.repeat k "[" ++ String.repeat k "]"


depth : D.Decoder Int
depth = D.list (D.lazy (\\_ -> depth)) |> D.map (\\ys -> 1 + List.foldl max 0 ys)


jsonCheck : Int -> String
jsonCheck k =
    case ( D.decodeString D.value (nested k), D.decodeString D.value (nested k) ) of
        ( Ok v, Ok w ) ->
            String.fromInt (String.length (E.encode 0 v))
                ++ (if v == w then " equal" else " unequal")
                ++ (case D.decodeValue depth v of
                        Ok d -> " depth " ++ String.fromInt d
                        Err _ -> " depth error")
        _ -> "not valid JSON"


main : Program () () ()
main =
    Platform.worker
        { init = \\_ -> let _ = Debug.log "r" (%(expr)s) in ( (), Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""

CHECKS = [
    ("foldr",        "String.fromInt (List.foldr (+) 0 xs)"),
    ("map-append",   "String.fromInt (List.length (List.map ((+) 1) xs ++ List.filter (\\x -> x > 5) xs))"),
    ("concatmap",    "String.fromInt (List.length (List.concatMap (\\x -> [ x, x ]) xs))"),
    ("unzip-index",  "String.fromInt (List.length (Tuple.first (List.unzip (List.indexedMap Tuple.pair xs))))"),
    ("eq-list",      "if xs == List.range 1 %d then \"eq\" else \"ne\"" % N),
    ("compare-list", "Debug.toString (compare xs (List.range 1 %d ++ [ 0 ]))" % N),
    ("show-list",    "String.fromInt (String.length (Debug.toString xs))"),
    ("sort",         "Debug.toString (List.head (List.sort (List.reverse xs)))"),
    ("dict",         "String.fromInt (Dict.size (Dict.fromList (List.map (\\x -> ( x, x )) xs)))"),
    ("set-foldr",    "String.fromInt (Set.foldr (+) 0 (Set.fromList xs))"),
    ("array",        "String.fromInt (List.length (Array.toList (Array.map ((+) 1) (Array.fromList xs))))"),
    ("string-join",  "String.fromInt (String.length (String.join \",\" (List.map String.fromInt xs)))"),
    ("string-list",  "String.fromInt (List.length (String.toList (String.fromList (List.map (\\_ -> 'a') xs))))"),
    ("json-list",    "String.fromInt (String.length (E.encode 0 (E.list E.int xs)))"),
    ("json-decode",  "Debug.toString (Result.map List.length (D.decodeString (D.list D.int) (E.encode 0 (E.list E.int xs))))"),
    ("json-%d" % JD, "jsonCheck %d" % JD),
    ("json-%d" % (JD + 1), "jsonCheck %d" % (JD + 1), 'r: "not valid JSON"\n'),     # past the wasm limit: the parser fails
    ("eq-custom",    "if build %d Nil == build %d Nil then \"eq\" else \"ne\"" % (N, N)),
    ("show-custom",  "String.fromInt (String.length (Debug.toString (build 10000 Nil)))"),
]

# expected engine stack needs: name -> why
KNOWN = {
    "show-custom": "generated Debug.toString recurses on the depth of a value, as Elm's _Debug_toString does (T3 small stack mode)",
}

STACK_TRAP = re.compile(r"call stack exhausted|stack overflow|wasm trap: call stack", re.I)


def sh(cmd, cwd=None, timeout=600):
    try:
        p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, errors="replace", timeout=timeout)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"


def run_wasm(wasm, stack=None):
    cmd = [os.environ.get("WASMTIME", "wasmtime"), "run"] + (["-W", "max-wasm-stack=%d" % stack] if stack else []) + [wasm]
    return sh(cmd)


def measure(wasm, want):
    lo, hi = 512 * 1024, 1024 * 1024
    while True:
        rc, out, _ = run_wasm(wasm, hi)
        if rc == 0 and out == want: break
        lo, hi = hi, hi * 2
        if hi > 1 << 30: return None
    while hi - lo > 64 * 1024:
        mid = (lo + hi) // 2 // 4096 * 4096
        rc, out, _ = run_wasm(wasm, mid)
        if rc == 0 and out == want: hi = mid
        else: lo = mid
    return hi


def one(name, expr, elm, work, expect=None):
    d = os.path.join(work, name); os.makedirs(os.path.join(d, "src"))
    open(os.path.join(d, "src", "Main.fmn"), "w").write(PRE % {"n": N, "expr": expr})
    json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
               "dependencies": {"direct": {"elm/core": "1.0.5", "elm/json": "1.1.3"}, "indirect": {}},
               "test-dependencies": {"direct": {}, "indirect": {}}}, open(os.path.join(d, "elm.json"), "w"))
    rc, so, se = sh([elm, "make", "src/Main.fmn", "--output=native.c"], cwd=d)
    if rc == 0: rc, so, se = sh(["gcc", "-std=c99", "-ffp-contract=off", "-O2", "native.c", "-o", "native", "-lm"], cwd=d)
    if rc != 0: return "FAIL", "native build: " + (se or so).strip()[-300:]
    rc, want, se = sh([os.path.join(d, "native")])
    if rc != 0: return "FAIL", "native run: exit %d %s" % (rc, se.strip()[-200:])
    if expect is not None: want = expect          # a check whose wasm output differs from native by design
    rc, so, se = sh([elm, "make", "src/Main.fmn", "--target=wasm", "--output=x.wasm"], cwd=d)
    if rc != 0: return "FAIL", "wasm build: " + (se or so).strip()[-300:]
    wasm = os.path.join(d, "x.wasm")
    rc, out, err = run_wasm(wasm)
    if rc == 0 and out == want:
        return ("FAIL", "listed in KNOWN but passes") if name in KNOWN else ("SAME", want.strip()[:60])
    if rc != 0 and STACK_TRAP.search(err):
        need = measure(wasm, want)
        what = ("needs max-wasm-stack %d KiB" % (need // 1024)) if need else "fails at 1 GiB too"
        return ("KNOWN", what + "; " + KNOWN[name]) if name in KNOWN else ("STACK", what)
    return "FAIL", "exit %d, output %r, native %r %s" % (rc, out[:80], want[:80], err.strip()[-200:])


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--elm", required=True); ap.add_argument("--only"); ap.add_argument("-j", type=int, default=4)
    a = ap.parse_args()
    if not os.environ.get("WASI_SDK_PATH"):
        print("w1depth: SKIP (WASI_SDK_PATH is not set)"); return 0
    elm = os.path.abspath(a.elm)
    checks = [c for c in CHECKS if not a.only or c[0] in a.only.split(",")]
    work = tempfile.mkdtemp(prefix="w1depth-", dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    counts = {}
    try:
        with cf.ThreadPoolExecutor(a.j) as ex:
            futs = [(c[0], ex.submit(one, c[0], c[1], elm, work, *c[2:])) for c in checks]
            for n, f in futs:
                st, detail = f.result()
                counts[st] = counts.get(st, 0) + 1
                print("%-6s %-14s %s" % (st, n, detail), flush=True)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    bad = counts.get("FAIL", 0) + counts.get("STACK", 0)
    print("w1depth: %d checks, %d same, %d known, %d stack, %d failed" % (len(checks), counts.get("SAME", 0), counts.get("KNOWN", 0),
                                                                        counts.get("STACK", 0), counts.get("FAIL", 0)))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
