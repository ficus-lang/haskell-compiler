#!/usr/bin/env python3
"""W64-LIT (Firmiana.WideLit): Word64 literals of 2^63 and above. Gate step `w64lit`.

Main.fmn logs values written as such literals: in C (gcc -O2, --rc and without) and in JavaScript (node) the lines are those of
expected.out, which Python makes from the same numbers. A literal of 2^63 or more at any other type, used or not, and one of 2^64
or more, is an error.

usage: run.py --elm BIN --safe tools/safe --elm-home DIR
"""
import argparse, json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
RT = os.path.join(os.path.dirname(REPO), "targets", "c")
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "timeout", "-k", "5", "120"]
HEAD = '''module Main exposing (main)

import Word64
import Int32


main : Program () () ()
main =
    Platform.worker { init = \\_ -> ( (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }


'''
BIG = "This integer is too large for an `Int`"
BAD = [
    ("int", "x : Int\nx =\n    9223372036854775808\n", BIG),
    ("int-negated", "x : Int\nx =\n    -9223372036854775808\n", BIG),
    ("number", "f x =\n    x + 18446744073709551615\n", BIG),
    ("float", "x : Float\nx =\n    9223372036854775808\n", BIG),
    ("int32", "x : Int32.Int32\nx =\n    9223372036854775808\n", BIG),
    ("pattern", "f : Int -> Int\nf n =\n    case n of\n        9223372036854775808 ->\n            1\n\n        _ ->\n            2\n", BIG),
    ("word64-2p64", "x : Word64.Word64\nx =\n    18446744073709551616\n", BIG),
]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--safe", required=True); ap.add_argument("--elm-home", required=True)
    a = ap.parse_args()
    a.elm = os.path.abspath(a.elm); a.safe = os.path.abspath(a.safe)
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home))
    tmp = tempfile.mkdtemp(prefix="w64lit-", dir=os.environ.get("CLAUDE_CODE_TMPDIR") or os.environ.get("TMPDIR"))
    elm_json = open(os.path.join(HERE, "..", "order", "elm.json")).read()
    ok = bad = 0

    def test(cond, name, why=""):
        nonlocal ok, bad
        print(("ok   " if cond else "FAIL ") + name + ("" if cond else ": " + why))
        ok += 1 if cond else 0; bad += 0 if cond else 1

    def project(name, source):
        d = os.path.join(tmp, name); os.makedirs(os.path.join(d, "src"))
        with open(os.path.join(d, "elm.json"), "w") as f: f.write(elm_json)
        with open(os.path.join(d, "src", "Main.fmn"), "w") as f: f.write(source)
        return d

    def make(d, out, *flags):
        return subprocess.run([a.safe, a.elm, "make", "src/Main.fmn", "--output=" + out, *flags], cwd=d, env=env, capture_output=True, text=True)

    want = open(os.path.join(HERE, "expected.out")).read()
    d = project("good", open(os.path.join(HERE, "Main.fmn")).read())
    logged = lambda r: "".join(l for l in (r.stdout + r.stderr).splitlines(True) if l.startswith("w: "))
    for name, flags in (("rc", ["--rc"]), ("norc", [])):
        c = make(d, name + ".c", *flags)
        g = subprocess.run(["gcc", "-std=c99", "-O2", "-ffp-contract=off", "-I", RT, name + ".c", "-o", name, "-lm"], cwd=d, capture_output=True, text=True) if c.returncode == 0 else c
        if g.returncode:
            test(False, "C " + name, (g.stdout + g.stderr)[-800:]); continue
        r = subprocess.run(CAP + ["./" + name], cwd=d, capture_output=True, text=True)
        test(r.returncode == 0 and logged(r) == want, "C " + name, logged(r))
    j = make(d, "x.js")
    if j.returncode:
        test(False, "JavaScript", (j.stdout + j.stderr)[-800:])
    else:
        r = subprocess.run(CAP + ["node", "-e", "require('./x.js').Elm.Main.init()"], cwd=d, capture_output=True, text=True)
        test(r.returncode == 0 and logged(r) == want, "JavaScript", logged(r) or r.stderr[-800:])
    for name, body, text in BAD:
        c = make(project(name, HEAD + body), "x.c")
        test(c.returncode != 0 and text in c.stdout + c.stderr, "refused " + name, (c.stdout + c.stderr)[-600:])
    shutil.rmtree(tmp, ignore_errors=True)
    print("w64lit: %d ok, %d failures" % (ok, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
