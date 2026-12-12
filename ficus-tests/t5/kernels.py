#!/usr/bin/env python3
"""kernels.py --compiler FICUS [--t5 EXE] [--work DIR] [--elm-home DIR] [--bench]
The kernels of the self-hosted compiler (ficus-tools/t5/kernel, T5-K1) and the pilots P-pure and P-uf against Haskell.
The cases are written once, in Haskell (kernels/*.hs): the Haskell program runs the compiler's own modules; t5 translates the
cases and every module they need, the kernels take the place of the hand written ones, and the C program must print the same
lines, byte for byte. So this tests the kernels, the translated modules and the translation of every call of a kernel.
run.py calls it when it runs all modules (gate step t5)."""
import argparse, json, os, shutil, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
TOOL = os.path.join(ROOT, "ficus-tools", "t5")
CASES = os.path.join(HERE, "kernels")
DIRS = ["compiler/src", "src/utils", "builder/src", "src/threaded"]     # T5-A5: ThreadSafe.* lives in src/threaded

MAIN = r'''module Main exposing (main)

import Compiler.KernelCases as KernelCases
import T5.IO
import Task


type Msg
    = Printed (Result T5.IO.Error (List String))


main : Program () () Msg
main =
    Platform.worker
        { init = \_ -> ( (), Task.attempt Printed KernelCases.allLines )
        , update =
            \(Printed result) model ->
                let
                    _ =
                        case result of
                            Ok lines ->
                                List.foldl (\line done -> Debug.log "T5" line :: done) [] lines

                            Err _ ->
                                [ Debug.log "T5" "exception" ]
                in
                ( model, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
'''


def merge(src, dst):
    shutil.copytree(src, dst, dirs_exist_ok=True)


def haskell(H, work, packages):
    """the sources as links, so that GHC compiles again only what changed; its HIE files; the printed lines"""
    d = os.path.join(work, "stage")
    for x in DIRS + ["terminal/impl", "terminal/src"]: os.makedirs(os.path.join(d, x), exist_ok=True)
    for x in DIRS:
        for e in os.listdir(os.path.join(d, x)):
            p = os.path.join(d, x, e)
            if os.path.islink(p): os.unlink(p)
        for e in os.listdir(os.path.join(ROOT, x)):
            # a Main of the compiler would hide the one of the cases
            if e != "Main.hs": os.symlink(os.path.join(ROOT, x, e), os.path.join(d, x, e))
    for f in sorted(os.listdir(CASES)):
        if f.endswith(".hs"): os.symlink(os.path.join(CASES, f), os.path.join(d, "compiler/src", f))
    H.write(os.path.join(d, "src/utils", "Paths_elm.hs"), "module Paths_elm (version) where\n\nimport Data.Version (Version, makeVersion)\n\n\nversion :: Version\nversion = makeVersion [0,19,3]\n")
    H.must("compiling the Haskell cases",
           ["ghc", "-v0", "-w", "-j1", "-O1", "-DFICUS_PERSISTENT_TYPES", "-fwrite-ide-info", "-outputdir", "o", "-hiedir=hie", "-i" + ":".join(DIRS)]
           + packages + ["compiler/src/Main.hs", "-o", "want", "+RTS", "-M6g", "-RTS"], d)
    return d, H.must("running the Haskell cases", H.limited(["timeout", "300", "./want"]), d).split("\n")[:-1]


def ficus(H, work, stage, t5, compiler, env):
    """the C program; the modules with holes that are in it"""
    kernel, lib = os.path.join(TOOL, "kernel"), os.path.join(work, "lib")
    shutil.rmtree(lib, ignore_errors=True)
    # types only, for what other kernels will bring: Kernel.Doc, Kernel.IO, Builder.File
    for s in (os.path.join(TOOL, "check", "stubs"), os.path.join(TOOL, "lib"), kernel): merge(s, lib)
    shutil.copy(os.path.join(CASES, "BenchSize.fic"), os.path.join(lib, "Compiler", "BenchSize.fic"))
    out = os.path.join(work, "translated"); shutil.rmtree(out, ignore_errors=True)
    H.must("t5 translate", [t5, "translate", "--hie", "hie", "--out", out, "--lib", lib, "--names", os.path.join(TOOL, "t5-names.tsv"), "--subset", "all"], stage, ok=(0, 2))
    p = os.path.join(work, "project"); shutil.rmtree(p, ignore_errors=True)
    src = os.path.join(p, "src")
    for s in (out, lib): merge(s, src)
    shutil.copy(os.path.join(CASES, "BenchSize.c"), src)
    shutil.copy(os.path.join(ROOT, "core-packages", "cmditch", "elm-bigint", "BigInt.fic"), src)
    H.write(os.path.join(src, "Main.fic"), MAIN)
    H.write(os.path.join(p, "elm.json"), json.dumps(
        {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
         "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
         "test-dependencies": {"direct": {}, "indirect": {}}}))
    H.must("ficus make", [compiler, "make", "src/Main.fic", "--output=main.c"], p, env)
    cs = sorted(f for f in os.listdir(src) if f.endswith(".c"))
    H.must("gcc", ["gcc", "-O1", "-w", "-ffp-contract=off", "main.c"] + ["src/" + c for c in cs] + ["-I" + os.path.join(ROOT, "runtime"), "-I.", "-o", "main", "-lm", "-lpthread"], p)
    return p


def check(H, t5, compiler, work, env, packages):
    """number of lines that differ"""
    work = os.path.join(work, "kernels"); os.makedirs(work, exist_ok=True)
    stage, want = haskell(H, work, packages)
    p = ficus(H, work, stage, t5, compiler, env)
    rc, out, err = H.run(H.limited(["timeout", "300", "./main"]), p)
    got = [json.loads(l[4:]) for l in out.split("\n") if l.startswith("T5: ")]
    for name, lines in (("want.txt", want), ("got.txt", got)): H.write(os.path.join(work, name), "".join(l + "\n" for l in lines))
    if rc: print("FAIL kernels: exit %d %s" % (rc, err.strip()[-300:]))
    bad = abs(len(want) - len(got))
    if bad: print("FAIL kernels: Haskell printed %d lines, Ficus %d" % (len(want), len(got)))
    for w, g in zip(want, got):
        if w == g: continue
        bad += 1
        at = next((j for j, (x, y) in enumerate(zip(w, g)) if x != y), min(len(w), len(g)))
        print("FAIL kernels %s: at %d\n  haskell %s\n  ficus   %s" % (" ".join(w.split()[:2])[:60], at, w[max(0, at - 60):at + 80], g[max(0, at - 60):at + 80]))
    print("t5 kernels: %d lines, %d differing" % (len(want), bad))
    return bad + (rc != 0)


BENCH = [("names in a Map", 1, 100000), ("String", 2, 200000), ("Builder", 3, 400000), ("Bytes.Encode, Decode", 4, 100000), ("Parse.Primitives", 5, 40000),
         ("DecisionTree", 6, 5000), ("unify one large", 7, 1000), ("unify sessions", 8, 10000), ("ByteString", 9, 400000), ("Elm.String", 10, 200000)]


def bench(H, work, env):
    """the larger cases of KernelBench.hs: CPU seconds, best of 3, at the size and four times the size; not a gate.
    The time of an empty case is taken off: Ficus computes the texts of the ordinary cases (top level values) at the start"""
    import resource
    p = os.path.join(work, "kernels", "project")
    H.must("gcc -O2", ["gcc", "-O2", "-w", "-ffp-contract=off", "main.c"] + sorted("src/" + f for f in os.listdir(os.path.join(p, "src")) if f.endswith(".c"))
           + ["-I" + os.path.join(ROOT, "runtime"), "-I.", "-o", "bench", "-lm", "-lpthread"], p)
    dirs = {"haskell": (os.path.join(work, "kernels", "stage"), "./want"), "ficus": (p, "./bench")}

    def once(side, which, size):
        cwd, exe = dirs[side]
        a = resource.getrusage(resource.RUSAGE_CHILDREN)
        rc, out, err = H.run(H.limited(["timeout", "100", exe]), cwd, dict(env, T5_BENCH="%d %d" % (which, size)))
        b = resource.getrusage(resource.RUSAGE_CHILDREN)
        lines = [l for l in out.split("\n") if l]
        if side == "ficus": lines = [json.loads(l[4:]) for l in lines if l.startswith("T5: ")]
        return b.ru_utime + b.ru_stime - a.ru_utime - a.ru_stime, lines if rc == 0 else ["exit %d" % rc]

    bad = 0
    start = {side: min(once(side, 10, 0)[0] for _ in range(3)) for side in dirs}
    print("start: haskell %.2f, ficus %.2f (taken off)" % (start["haskell"], start["ficus"]))
    print("%-22s %8s  %s" % ("case", "size", "haskell  ficus (seconds)  ficus/haskell   growth at 4 times the size: haskell ficus"))
    for name, which, size in BENCH:
        row = {}
        for s in (size, 4 * size):
            runs = {side: [once(side, which, s) for _ in range(3)] for side in dirs}
            if runs["haskell"][0][1] != runs["ficus"][0][1]: bad += 1; print("FAIL bench %s %d: %s | %s" % (name, s, runs["haskell"][0][1], runs["ficus"][0][1]))
            row[s] = {side: max(0.005, min(t for t, _ in r) - start[side]) for side, r in runs.items()}
        a, b = row[size], row[4 * size]
        print("%-22s %8d  %7.2f %7.2f  %6.2f   %5.1f %5.1f" % (name, 4 * size, b["haskell"], b["ficus"], b["ficus"] / b["haskell"], b["haskell"] / a["haskell"], b["ficus"] / a["ficus"]))
    return bad


def main():
    import run as H
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True); ap.add_argument("--t5"); ap.add_argument("--elm-home")
    ap.add_argument("--bench", action="store_true", help="also time the larger cases (not a gate)")
    ap.add_argument("--work", default=os.path.join(ROOT, "dist-newstyle", "t5-harness"))
    a = ap.parse_args()
    work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True)
    try:
        env = H.environment(a.elm_home, work)
        bad = check(H, H.translator(a.t5), os.path.abspath(a.compiler), work, env, H.dependencies(work))
        return (bad + (bench(H, work, env) if a.bench and not bad else 0)) != 0
    except H.Failed as e:
        print("FAIL kernels: %s" % e); return 1


if __name__ == "__main__":
    sys.exit(main())
