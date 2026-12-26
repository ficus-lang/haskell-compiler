#!/usr/bin/env python3
"""selfhost.py (T5-rules5) -- the cell that only the self-hosted compiler has (compiler/src/Firmiana/Mono/Cell.hs):
1. selfhost/user: a user's project with a module Kernel.IORef and a constructor FmnCell. Without FIRMIANA_SELFHOST=1 that module is code
   like any other, in C and in JavaScript, and nothing of the cell is in the C; with it the two functions are the compiler's kernels.
2. selfhost/order: reads of cells around writes, on the real kernel, against the same steps in Haskell; with and without --rc, at
   -O0, -O2 and -O3, and with the passes of the compiler that move code switched off.
3. T5.Crash with --optimize, which refuses Debug.todo: the message, and exit status 1 (CS-2)."""
import json, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
CASES = os.path.join(HERE, "selfhost")
LEGS = [("--rc", {}, ["-O0", "-O2", "-O3"]), ("--no-rc", {}, ["-O2"]), ("--rc", {"FIRMIANA_NO_INLINE": "1"}, ["-O2"]), ("--rc", {"FIRMIANA_NO_KNOWN": "1"}, ["-O2"])]


def logged(out):
    return [json.loads(l[4:]) for l in out.split("\n") if l.startswith("T5: ")]


def check(say, H, kernels, compiler, env, work):
    plain = dict(env); plain.pop("FIRMIANA_SELFHOST", None)
    cell = dict(env, FIRMIANA_SELFHOST="1")
    user(say, H, kernels, compiler, plain, cell, os.path.join(work, "selfhost-user"))
    order(say, H, kernels, compiler, cell, os.path.join(work, "selfhost-order"))
    crash(say, H, kernels, compiler, cell, os.path.join(work, "selfhost-crash"))


def user(say, H, kernels, compiler, plain, cell, d):
    shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(os.path.join(CASES, "user"), os.path.join(d, "src"))
    json.dump(kernels.ELM, open(os.path.join(d, "elm.json"), "w"))
    for name, e, want, inside in (("without FIRMIANA_SELFHOST", plain, "kept, still 1: ()", False), ("FIRMIANA_SELFHOST=0", dict(plain, FIRMIANA_SELFHOST="0"), "kept, still 1: ()", False),
                                  ("FIRMIANA_SELFHOST=1", cell, "replaced, now 2: ()", True)):
        H.must("fmn make", [compiler, "make", "src/Main.fmn", "--output=main.c"], d, e)
        H.must("gcc", ["gcc", "-O1", "-w", "-ffp-contract=off", "main.c", "-o", "main", "-lm", "-lpthread"], d)
        out = H.must("running", H.limited(["timeout", "20", "./main"]), d).strip()
        there = "fmn_cell_overwrite" in open(os.path.join(d, "main.c"), encoding="utf8").read()
        say(out == want and there == inside, "a user's Kernel.IORef, %s: %s%s" % (name, out, "" if there == inside else ", and the C %s the cell" % ("has" if there else "does not have")))
    H.must("fmn make to JavaScript", [compiler, "make", "src/Main.fmn", "--output=main.js"], d, plain)
    H.write(os.path.join(d, "run.js"), "require('./main.js').Elm.Main.init({ flags: null });\n")
    out = H.must("node", H.limited(["timeout", "20", "node", "run.js"]), d).strip()
    say(out == "kept, still 1: ()", "a user's Kernel.IORef, JavaScript: " + out)


CRASH = """module Main exposing (main)

import T5.Crash
import T5.Vector
import Vector


main : Program () Int ()
main =
    Platform.worker
        { init = \\_ -> ( %s, Cmd.none ), update = \\_ model -> ( model, Cmd.none ), subscriptions = \\_ -> Sub.none }
"""


def crash(say, H, kernels, compiler, env, d):
    shutil.rmtree(d, ignore_errors=True); kernels.project(d, [])
    for what, value, code, text in (("T5.Crash.crash", 'String.length (T5.Crash.crash "here" 7 "made to fail")', 1, "made to fail\n\nhere (line 7)"),
                                    ("T5.Vector.last of nothing", "T5.Vector.last Vector.empty", 1, "T5.Vector.last: empty"), ("T5.Vector.last", "T5.Vector.last (Vector.fromList [ 1, 2 ])", 0, "")):
        H.write(os.path.join(d, "src", "Main.fmn"), CRASH % value)
        H.must("fmn make --optimize", [compiler, "make", "src/Main.fmn", "--optimize", "--output=main"], d, env)
        p = subprocess.run(H.limited(["timeout", "20", "./main"]), cwd=d, capture_output=True, text=True)
        say(p.returncode == code and text in p.stderr, "%s, --optimize: exit %d, %r" % (what, p.returncode, p.stderr[-80:]))


def order(say, H, kernels, compiler, env, d):
    shutil.rmtree(d, ignore_errors=True)
    kernels.project(d, [])
    for f in ("Main.hs", "Main.fmn"): shutil.copy(os.path.join(CASES, "order", f), os.path.join(d, "src") if f.endswith(".fmn") else d)
    H.must("ghc", ["ghc", "-v0", "-O1", "Main.hs", "-o", "want", "+RTS", "-M6g", "-RTS"], d)
    want = H.must("running the Haskell program", H.limited(["timeout", "20", "./want"]), d).split("\n")[:-1] + ["late five"]
    for rc, off, levels in LEGS:
        H.must("fmn make", [compiler, "make", "src/Main.fmn", rc, "--output=main.c"], d, dict(env, **off))
        for level in levels:
            H.must("gcc", ["gcc", level, "-w", "-ffp-contract=off", "-ffunction-sections", "-Wl,--gc-sections", "-I", os.path.join(kernels.ROOT, "runtime"), "main.c"]
                   + kernels.sources() + ["-o", "main", "-lm", "-lpthread", "-lz"], d)
            got = logged(H.must("running", H.limited(["timeout", "20", "./main"]), d))
            bad = [(w, g) for w, g in zip(want, got) if w != g]
            say(got == want, "reads around writes %s %s%s: %d lines as in Haskell%s" % (rc, level, "".join(" " + k for k in off), len(want) - len(bad), "" if got == want else ", not " + str(bad[:3] or (len(want), len(got)))))


def main():
    """selfhost.py COMPILER WORK: alone"""
    sys.path.insert(0, HERE)
    import run as H
    sys.path.insert(0, os.path.join(H.TOOL, "check"))
    import kernels
    work = os.path.abspath(sys.argv[2]); os.makedirs(work, exist_ok=True)
    failed = []

    def say(ok, text):
        print(("ok    " if ok else "FAIL  ") + text); sys.stdout.flush()
        if not ok: failed.append(text)

    env = dict(os.environ, ELM_HOME=kernels.home(work)); env.pop("FIRMIANA_HOME", None)
    check(say, H, kernels, os.path.abspath(sys.argv[1]), env, work)
    return 1 if failed else 0


if __name__ == "__main__": sys.exit(main())
