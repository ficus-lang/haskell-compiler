#!/usr/bin/env python3
"""STR-1: the two loops that take a String apart one character at a time. A benchmark run by hand, not a gate step.

  drop     src |> String.dropLeft pos |> String.uncons, for each position
  uncons   case String.uncons s of Just ( c, rest ) -> loop rest

Texts: ascii "abcdefghij", bmp "aéb中cñd国e€" (one, two and three byte characters), repeated up to N characters. No character above
U+FFFF, so that Elm's positions are Ficus's. Every program prints a sum over the characters, and the output must equal that of Elm
(node). Legs: node (Elm 0.19.3 --optimize), and per Ficus binary C (--rc, gcc -O2) and WASM (wasmtime). The time is the whole
process, the least of --runs, less that of the same program with N = 0 (start-up) when --net is given.

usage: run.py --elm-ref ELM0193 --bin NAME=FICUS [--bin NAME=FICUS ...] --elm-home DIR [--sizes 50000,100000,200000] [--runs 3] [--net]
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
"""}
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


def timed(cmd, d, env, runs):
    best, out = None, None
    for _ in range(runs):
        # the scope is made once, around a shell-free timer, so that systemd-run's own time is not measured
        r = run([sys.executable, "-c", "import subprocess,sys,time\nt=time.perf_counter()\np=subprocess.run(sys.argv[1:],capture_output=True,text=True)\nt=time.perf_counter()-t\nprint(t)\nsys.stdout.write(p.stdout)\nsys.exit(p.returncode)"] + cmd, d, env)
        t, _, o = r.partition("\n")
        out = o.strip().splitlines()[-1] if o.strip() else ""
        best = float(t) if best is None else min(best, float(t))
    return best * 1000, out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm-ref", required=True); ap.add_argument("--bin", action="append", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--sizes", default="50000,100000,200000"); ap.add_argument("--runs", type=int, default=3); ap.add_argument("--net", action="store_true")
    a = ap.parse_args()
    sizes = [int(x) for x in a.sizes.split(",")]
    bins = [b.split("=", 1) for b in a.bin]
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home), PATH=":".join(p for p in os.environ["PATH"].split(":") if "wasi-sdk" not in p))
    tmp = tempfile.mkdtemp(prefix="strloop-", dir=os.environ.get("TMPDIR"))
    legs = ["node"] + [n + " " + k for n, _ in bins for k in ("C", "WASM")]
    print("ms".ljust(22) + "".join(l.rjust(14) for l in legs))
    bad = 0
    for loop in LOOP:
        for kind in TEXT:
            base = {}
            for n in ([0] if a.net else []) + sizes:
                d = os.path.join(tmp, "%s-%s-%d" % (loop, kind, n)); os.makedirs(os.path.join(d, "src"))
                json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
                           "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
                           "test-dependencies": {"direct": {}, "indirect": {}}}, open(os.path.join(d, "elm.json"), "w"))
                open(os.path.join(d, "src", "Main.elm"), "w").write(MAIN % (n // 10, TEXT[kind], LOOP[loop]))
                run([os.path.abspath(a.elm_ref), "make", "src/Main.elm", "--optimize", "--output=elm.js"], d, env)
                cmds = [["node", "-e", NODE]]
                for name, b in bins:
                    run([os.path.abspath(b), "make", "src/Main.elm", "--output=" + name], d, env)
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
