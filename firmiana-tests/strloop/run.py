#!/usr/bin/env python3
"""STR-1: the loops that take a String apart one character at a time: a benchmark, and with --gate the gate step strloop (STR-3).

  drop     src |> String.dropLeft pos |> String.uncons, for each position
  uncons   case String.uncons s of Just ( c, rest ) -> loop rest
  peek     case String.uncons s of Just ( c, _ ) -> loop (String.dropLeft 1 s)
  left     String.left 1 s, then loop (String.dropLeft 1 s)
  trim     peek, with String.trim (String.dropLeft 1 s): nothing is cut at the right, so the rest is a view (INTEG-15, STR-3 review 1)
  trimright  the same with String.trimRight. Elm's trimRight is quadratic (20 s for 200,000 characters), so with --gate Elm runs peek on the
           same text: it has no white space at its end, so trimRight changes nothing

Texts: ascii "abcdefghij", bmp "aéb中cñd国e€" (one, two and three byte characters), repeated up to N characters. No character above
U+FFFF, so that Elm's positions are Firmiana's. Every program prints a sum over the characters, and the output must equal that of Elm
(node). Legs: node (Elm 0.19.3 --optimize), and per Firmiana binary C (--rc, gcc -O2) and WASM (wasmtime). The time is the whole
process, the least of --runs, less that of the same program with N = 0 (start-up) when --net is given.

--gate: 100,000 and 200,000 characters on C and WASM (with WASI_SDK_PATH and wasmtime). With suffix views every loop is linear; a loop that
copies the rest at each step needs 400 ms more for the longer text, a linear one less than 10. The step fails when the longer text needs
more than GROWTH ms more (least of --runs; measured once more before it fails). Then the memory cases: a program that keeps 200 short rests of texts
of 1 MB each, which `uncons` must not keep alive (the copy rule of runtime/fmn_strview.h), one that keeps 200 results of `String.right 300 text ++ ""` (the
empty append is a copy of its own, STR-3.md limit 3; without it the peak is 200 MB), and one that walks a text of 40 MB; the limit
is the peak resident memory, C only.

usage: run.py [--gate] --elm-ref ELM0193 --bin NAME=FIRMIANA [--bin NAME=FIRMIANA ...] --elm-home DIR [--sizes 50000,100000,200000] [--runs 3] [--net]
"""
import argparse, json, os, shutil, subprocess, sys, tempfile, time

CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "300"]
TEXT = {"ascii": "abcdefghij", "bmp": "aéb中cñd国e€"}
LOOP = {
    "drop": """
total : String -> Int
total src =
    walk src 0 0


walk : String -> Int -> Int -> Int
walk src pos acc =
    case src |> String.dropLeft pos |> String.uncons of
        Just ( c, _ ) ->
            walk src (pos + 1) (add c acc)

        Nothing ->
            acc
""",
    "uncons": """
total : String -> Int
total s =
    walk s 0


walk : String -> Int -> Int
walk s acc =
    case String.uncons s of
        Just ( c, rest ) ->
            walk rest (add c acc)

        Nothing ->
            acc
""",
    "peek": """
total : String -> Int
total s =
    walk s 0


walk : String -> Int -> Int
walk s acc =
    case String.uncons s of
        Just ( c, _ ) ->
            walk (String.dropLeft 1 s) (add c acc)

        Nothing ->
            acc
""",
    "left": """
total : String -> Int
total s =
    walk s 0


walk : String -> Int -> Int
walk s acc =
    case String.left 1 s of
        "" ->
            acc

        one ->
            walk (String.dropLeft 1 s) (String.foldl add acc one)
"""}
for trim in ("trim", "trimRight"): LOOP[trim.lower()] = LOOP["peek"].replace("walk (String.dropLeft 1 s)", "walk (String.%s (String.dropLeft 1 s))" % trim)
SPACED = {"ascii": "ab cd\\tefgh", "bmp": "aé 中c ñ国 €"}       # the texts of the trim loops: ten characters, white space inside
def texts(loop): return SPACED if loop.startswith("trim") else TEXT
GROWTH = 100            # ms
# name: (the sum over the program's text, expected output, peak MB). The list is used twice: a list used once is fused away and nothing is kept
# (until INTEG-15 keeprest could not fail)
MEMORY = {
    "keeprest": ("""
total : String -> Int
total _ =
    let
        parts =
            List.map short (List.range 1 200)
    in
    List.sum (List.map String.length parts) + List.length (List.filter String.isEmpty parts)


short : Int -> String
short k =
    case String.uncons (String.dropLeft 999000 (String.repeat 100000 (String.fromInt (modBy 10 k) ++ "bcdefghij"))) of
        Just ( _, rest ) ->
            rest

        Nothing ->
            ""
""", "199800", 40),
    "keepcopy": ("""
total : String -> Int
total _ =
    let
        parts =
            List.map short (List.range 1 200)
    in
    List.sum (List.map String.length parts) + List.length (List.filter String.isEmpty parts)


short : Int -> String
short k =
    String.right 300 (String.repeat 100000 (String.fromInt (modBy 10 k) ++ "bcdefghij")) ++ ""
""", "60000", 40),
    "walk40mb": ("""
total : String -> Int
total _ =
    walk (String.repeat 4000000 "abcdefghij") 0


walk : String -> Int -> Int
walk s acc =
    case String.uncons s of
        Just ( c, rest ) ->
            walk rest (add c acc)

        Nothing ->
            acc
""", None, 130)}
MAIN = """port module Main exposing (main)

import Platform


port out : String -> Cmd msg


main : Program () () ()
main =
    Platform.worker
        { init = \\_ -> ( (), out (String.fromInt (total (String.repeat %d "%s"))) )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }


add : Char -> Int -> Int
add c acc =
    modBy 1000003 (acc * 31 + Char.toCode c)

%s"""
NODE = "require('./elm.js').Elm.Main.init().ports.out.subscribe(s => console.log(s))"


def run(cmd, d, env):
    p = subprocess.run(CAP + cmd, cwd=d, env=env, capture_output=True, text=True)
    if p.returncode: sys.exit("FAIL %s: %s" % (" ".join(cmd), (p.stdout + p.stderr)[-800:]))
    return p.stdout


def project(d, n, text, loop):
    os.makedirs(os.path.join(d, "src"))
    json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
               "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
               "test-dependencies": {"direct": {}, "indirect": {}}}, open(os.path.join(d, "elm.json"), "w"))
    open(os.path.join(d, "src", "Main.elm"), "w").write(MAIN % (n // 10, text, loop))


def timed(cmd, d, env, runs):
    best, out = None, None
    for _ in range(runs):
        # the scope is made once, around a shell-free timer, so that systemd-run's own time is not measured
        r = run([sys.executable, "-c", "import subprocess,sys,time\nt=time.perf_counter()\np=subprocess.run(sys.argv[1:],capture_output=True,text=True)\nt=time.perf_counter()-t\nprint(t)\nsys.stdout.write(p.stdout)\nsys.exit(p.returncode)"] + cmd, d, env)
        t, _, o = r.partition("\n")
        out = o.strip().splitlines()[-1] if o.strip() else ""
        best = float(t) if best is None else min(best, float(t))
    return best * 1000, out


def peak(cmd, d, env):
    """the output and the peak resident memory (MB) of a program"""
    r = run([sys.executable, "-c", "import resource,subprocess,sys\np=subprocess.run(sys.argv[1:],capture_output=True,text=True)\nprint(resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss/1024)\nsys.stdout.write(p.stdout)\nsys.exit(p.returncode)"] + cmd, d, env)
    m, _, o = r.partition("\n")
    return o.strip(), float(m)


def gate(a, firmiana, env, tmp):
    wasm = bool(os.environ.get("WASI_SDK_PATH")) and shutil.which("wasmtime", path=env["PATH"]) is not None
    checks = bad = 0
    for loop in LOOP:
        for kind in texts(loop):
            t = {}
            for n in (100000, 200000):
                e = os.path.join(tmp, "%s-%s-%d-elm" % (loop, kind, n)); project(e, n, texts(loop)[kind], LOOP["peek" if loop == "trimright" else loop])
                run([os.path.abspath(a.elm_ref), "make", "src/Main.elm", "--optimize", "--output=elm.js"], e, env)
                want = run(["node", "-e", NODE], e, env).strip()
                d = os.path.join(tmp, "%s-%s-%d" % (loop, kind, n)); project(d, n, texts(loop)[kind], LOOP[loop])
                for leg, out, cmd in [("C", "prog", ["./prog"])] + ([("WASM", "prog.wasm", ["wasmtime", "run", "prog.wasm"])] if wasm else []):
                    run([os.path.abspath(firmiana), "make", "src/Main.elm", "--optimize", "--output=" + out], d, env)
                    ms, o = timed(cmd, d, env, a.runs)
                    t[leg, n] = (ms, cmd, d)
                    checks += 1
                    if want not in o: bad += 1; print("FAIL %s %s %d %s: %r, Elm %r" % (loop, kind, n, leg, o, want))
            for leg in ("C", "WASM") if wasm else ("C",):
                lo, hi = t[leg, 100000], t[leg, 200000]
                grow = hi[0] - lo[0]
                if grow > GROWTH: grow = timed(hi[1], hi[2], env, 3 * a.runs)[0] - min(lo[0], timed(lo[1], lo[2], env, 3 * a.runs)[0])
                checks += 1
                if grow > GROWTH: bad += 1; print("FAIL %s %s %s: 200,000 characters need %.0f ms more than 100,000 (limit %d): not linear" % (loop, kind, leg, grow, GROWTH))
                else: print("%-24s +%.1f ms" % ("%s %s %s" % (loop, kind, leg), grow))
    for name, (loop, want, limit) in MEMORY.items():
        d = os.path.join(tmp, name); project(d, 0, "", loop)
        run([os.path.abspath(firmiana), "make", "src/Main.elm", "--optimize", "--output=prog"], d, env)
        o, mb = peak(["./prog"], d, env)
        checks += 1
        if mb > limit or (want is not None and want not in o): bad += 1; print("FAIL %s: output %r (expected %r), peak %.0f MB (limit %d)" % (name, o, want, mb, limit))
        else: print("%-24s peak %.1f MB" % (name, mb))
    shutil.rmtree(tmp)
    print("strloop: %d checks, %d failed%s" % (checks, bad, "" if wasm else " (no WASM: WASI_SDK_PATH or wasmtime is missing)"))
    sys.exit(bad != 0)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm-ref", required=True); ap.add_argument("--bin", action="append", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--sizes", default="50000,100000,200000"); ap.add_argument("--runs", type=int, default=3); ap.add_argument("--net", action="store_true"); ap.add_argument("--gate", action="store_true")
    a = ap.parse_args()
    sizes = [int(x) for x in a.sizes.split(",")]
    bins = [b.split("=", 1) for b in a.bin]
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home), PATH=":".join(p for p in os.environ["PATH"].split(":") if "wasi-sdk" not in p))
    tmp = tempfile.mkdtemp(prefix="strloop-", dir=os.environ.get("TMPDIR"))
    if a.gate: return gate(a, bins[0][1], env, tmp)
    legs = ["node"] + [n + " " + k for n, _ in bins for k in ("C", "WASM")]
    print("ms".ljust(22) + "".join(l.rjust(14) for l in legs))
    bad = 0
    for loop in LOOP:
        for kind in texts(loop):
            base = {}
            for n in ([0] if a.net else []) + sizes:
                d = os.path.join(tmp, "%s-%s-%d" % (loop, kind, n)); project(d, n, texts(loop)[kind], LOOP[loop])
                run([os.path.abspath(a.elm_ref), "make", "src/Main.elm", "--optimize", "--output=elm.js"], d, env)
                cmds = [["node", "-e", NODE]]
                for name, b in bins:
                    run([os.path.abspath(b), "make", "src/Main.elm", "--optimize", "--output=" + name], d, env)
                    run([os.path.abspath(b), "make", "src/Main.elm", "--output=" + name + ".wasm"], d, env)
                    cmds += [["./" + name], ["wasmtime", "run", name + ".wasm"]]
                row, want = [], None
                for leg, c in zip(legs, cmds):
                    t, o = timed(c, d, env, a.runs)
                    if want is None: want = o
                    elif want not in o: bad += 1; print("FAIL %s %s %d %s: %r, Elm %r" % (loop, kind, n, leg, o, want))
                    row.append(t)
                if n == 0: base = dict(enumerate(row)); continue
                print(("%s %s %d" % (loop, kind, n)).ljust(22) + "".join(("%.1f" % max(0.0, t - base.get(i, 0.0))).rjust(14) for i, t in enumerate(row)), flush=True)
    shutil.rmtree(tmp)
    print("strloop: %d output differences" % bad)
    sys.exit(bad != 0)


if __name__ == "__main__":
    main()
