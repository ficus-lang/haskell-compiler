#!/usr/bin/env python3
"""pilots.py --compiler FIRMIANA [--t5 EXE] [--work DIR] [--bench]
The kernels of the self-hosted compiler (firmiana-tools/t5/kernel, T5-K1) and the pilots P-pure and P-uf against Haskell.
The cases are written once, in Haskell (kernels/*.hs): the Haskell program runs the compiler's own modules; t5 translates the
cases and every module they need, the kernels take the place of the hand written ones, and the C program must print the same
lines, byte for byte. So this tests the kernels, the translated modules and the translation of every call of a kernel.
run.py calls it when it runs all modules (gate step t5)."""
import argparse, glob, json, os, shutil, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
TOOL = os.path.join(ROOT, "firmiana-tools", "t5")
sys.path.insert(0, os.path.join(TOOL, "check"))
import kernels

CASES = os.path.join(HERE, "kernels")
DIRS = ["compiler/src", "src/utils", "src/sequential", "builder/src"]
AUTOGEN = "autogen"
TERMINAL = ["Develop/LoopbackHost.hs"]      # modules of terminal/src that cases use (WIN-FIX1: KernelLoopback), linked into compiler/src
BY_HAND = ["BenchSize", "Counter"]          # modules of the cases with a Firmiana text and C of their own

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


def switches():
    """the environment that KernelLibrary.hs reads"""
    return dict(os.environ, T5_SWITCH="1", T5_EMPTY="", T5_TEXT="a=\u03bb b", T5_NUMBER="42", FMN_RESOLVE_TRACE="trace.txt")


def merge(src, dst):
    shutil.copytree(src, dst, dirs_exist_ok=True)


def sources(H, work, cases):
    """the compiler's sources and the cases as links in work/stage, so that GHC compiles again only what changed"""
    d = os.path.join(work, "stage")
    for x in DIRS + ["terminal/impl", "terminal/src"]: os.makedirs(os.path.join(d, x), exist_ok=True)
    for x in DIRS:
        for e in os.listdir(os.path.join(d, x)):
            p = os.path.join(d, x, e)
            if os.path.islink(p): os.unlink(p)
        for e in os.listdir(os.path.join(ROOT, x)):
            # a Main of the compiler would hide the one of the cases
            if e != "Main.hs": os.symlink(os.path.join(ROOT, x, e), os.path.join(d, x, e))
    for f in sorted(os.listdir(cases)):
        if f.endswith(".hs"): os.symlink(os.path.join(cases, f), os.path.join(d, "compiler/src", f))
    for f in TERMINAL:
        q = os.path.join(d, "compiler/src", f)
        os.makedirs(os.path.dirname(q), exist_ok=True)
        if not os.path.lexists(q): os.symlink(os.path.join(ROOT, "terminal/src", f), q)
    # for the splices of embedFiles, and for t5 (T5.Embedded)
    for x in ("runtime", "overlay", "core-packages", "elm.cabal"):
        if not os.path.lexists(os.path.join(d, x)): os.symlink(os.path.join(ROOT, x), os.path.join(d, x))
    # what Cabal makes is not a source of the compiler: t5 has a value of its own for it (T5.Embedded)
    H.write(os.path.join(d, AUTOGEN, "Paths_elm.hs"), "module Paths_elm (version) where\n\nimport Data.Version (Version, makeVersion)\n\n\nversion :: Version\nversion = makeVersion [0,19,3]\n")
    return d


def ghc(packages):
    """with the HIE files that t5 reads"""
    return ["ghc", "-v0", "-w", "-j1", "-O1", "-DFIRMIANA_PERSISTENT_TYPES", "-fwrite-ide-info", "-outputdir", "o", "-hiedir=hie", "-i" + ":".join(DIRS + [AUTOGEN])] + packages


def haskell(H, work, packages):
    """the directory of the Haskell program; the printed lines"""
    d = sources(H, work, CASES)
    H.must("compiling the Haskell cases", ghc(packages) + ["compiler/src/Main.hs", "-o", "want", "+RTS", "-M6g", "-RTS"], d)
    return d, H.must("running the Haskell cases", H.limited(["timeout", "300", "./want"]), d, switches()).split("\n")[:-1]


def firmiana(H, work, stage, t5, compiler, env, program=MAIN, level="-O1"):
    """the directory of the C program, from every module that has a HIE file"""
    lib = os.path.join(work, "lib"); shutil.rmtree(lib, ignore_errors=True)
    for s in (os.path.join(TOOL, "lib"), kernels.KERNEL): merge(s, lib)
    for x in BY_HAND: shutil.copy(os.path.join(CASES, x + ".fmn"), os.path.join(lib, "Compiler"))
    out = os.path.join(work, "translated"); shutil.rmtree(out, ignore_errors=True)
    H.must("t5 translate", [t5, "translate", "--hie", "hie", "--out", out, "--lib", lib, "--names", os.path.join(TOOL, "t5-names.tsv"), "--subset", "all"], stage, ok=(0, 2))
    p = kernels.project(os.path.join(work, "project"), [out, lib])
    H.write(os.path.join(p, "src", "Main.fmn"), program)
    H.must("fmn make", [compiler, "make", "src/Main.fmn", "--output=main.c"], p, env)
    H.must("gcc", gcc(level, "main"), p)
    return p


def gcc(level, name):
    return (["gcc", level, "-w", "-ffp-contract=off", "-ffunction-sections", "-Wl,--gc-sections", "main.c"] + sorted(glob.glob(os.path.join(kernels.KERNEL, "*.c")))
            + [os.path.join(CASES, x + ".c") for x in BY_HAND] + ["-I" + os.path.join(ROOT, "runtime"), "-o", name, "-lm", "-lpthread", "-lz"])


def environment(work):
    """with elm/bytes, which the kernels need"""
    env = dict(os.environ, ELM_HOME=kernels.home(work))
    env.pop("FIRMIANA_HOME", None)
    return env


def check(H, t5, compiler, work, packages):
    """number of lines that differ"""
    work = os.path.join(work, "kernels"); os.makedirs(work, exist_ok=True)
    env = environment(work)
    stage, want = haskell(H, work, packages)
    p = firmiana(H, work, stage, t5, compiler, env)
    rc, out, err = H.run(H.limited(["timeout", "300", "./main"]), p, switches())
    got = [json.loads(l[4:]) for l in out.split("\n") if l.startswith("T5: ")]
    for name, lines in (("want.txt", want), ("got.txt", got)): H.write(os.path.join(work, name), "".join(l + "\n" for l in lines))
    if rc: print("FAIL kernels: exit %d %s" % (rc, err.strip()[-300:]))
    bad = abs(len(want) - len(got))
    # unit cases (KernelLoopback): a line that says WRONG is a failure, whether both sides print it or not
    wrong = [w for w in want if w.endswith(" WRONG") or " WRONG, " in w]
    for w in wrong[:20]: print("FAIL kernels: unit case: %s" % w[:200])
    if bad: print("FAIL kernels: Haskell printed %d lines, Firmiana %d" % (len(want), len(got)))
    for w, g in zip(want, got):
        if w == g: continue
        bad += 1
        at = next((j for j, (x, y) in enumerate(zip(w, g)) if x != y), min(len(w), len(g)))
        print("FAIL kernels %s: at %d\n  haskell %s\n  fmn   %s" % (" ".join(w.split()[:2])[:60], at, w[max(0, at - 60):at + 80], g[max(0, at - 60):at + 80]))
    print("t5 kernels: %d lines, %d differing, %d unit cases wrong" % (len(want), bad, len(wrong)))
    return bad + len(wrong) + (rc != 0)


BENCH = [("names in a Map", 1, 100000), ("String", 2, 200000), ("Builder", 3, 400000), ("Bytes.Encode, Decode", 4, 100000), ("Parse.Primitives", 5, 40000),
         ("DecisionTree", 6, 5000), ("unify one large", 7, 1000), ("unify sessions", 8, 10000), ("ByteString", 9, 400000), ("Elm.String", 10, 200000)]


def bench(H, work):
    """the larger cases of KernelBench.hs: CPU seconds, best of 3, at the size and four times the size; not a gate.
    The time of an empty case is taken off: Firmiana computes the texts of the ordinary cases (top level values) at the start"""
    import resource
    p = os.path.join(work, "kernels", "project")
    H.must("gcc -O2", gcc("-O2", "bench"), p)
    dirs = {"haskell": (os.path.join(work, "kernels", "stage"), "./want"), "firmiana": (p, "./bench")}

    def once(side, which, size):
        cwd, exe = dirs[side]
        a = resource.getrusage(resource.RUSAGE_CHILDREN)
        rc, out, err = H.run(H.limited(["timeout", "100", exe]), cwd, dict(os.environ, T5_BENCH="%d %d" % (which, size)))
        b = resource.getrusage(resource.RUSAGE_CHILDREN)
        lines = [l for l in out.split("\n") if l]
        if side == "firmiana": lines = [json.loads(l[4:]) for l in lines if l.startswith("T5: ")]
        return b.ru_utime + b.ru_stime - a.ru_utime - a.ru_stime, lines if rc == 0 else ["exit %d" % rc]

    bad = 0
    start = {side: min(once(side, 10, 0)[0] for _ in range(3)) for side in dirs}
    print("start: haskell %.2f, fmn %.2f (taken off)" % (start["haskell"], start["firmiana"]))
    print("%-22s %8s  %s" % ("case", "size", "haskell  fmn (seconds)  firmiana/haskell   growth at 4 times the size: haskell fmn"))
    for name, which, size in BENCH:
        row = {}
        for s in (size, 4 * size):
            runs = {side: [once(side, which, s) for _ in range(3)] for side in dirs}
            if runs["haskell"][0][1] != runs["firmiana"][0][1]: bad += 1; print("FAIL bench %s %d: %s | %s" % (name, s, runs["haskell"][0][1], runs["firmiana"][0][1]))
            row[s] = {side: max(0.005, min(t for t, _ in r) - start[side]) for side, r in runs.items()}
        a, b = row[size], row[4 * size]
        print("%-22s %8d  %7.2f %7.2f  %6.2f   %5.1f %5.1f" % (name, 4 * size, b["haskell"], b["firmiana"], b["firmiana"] / b["haskell"], b["haskell"] / a["haskell"], b["firmiana"] / a["firmiana"]))
    return bad


def main():
    import run as H
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True); ap.add_argument("--t5")
    ap.add_argument("--bench", action="store_true", help="also time the larger cases (not a gate)")
    ap.add_argument("--work", default=os.path.join(ROOT, "dist-newstyle", "t5-harness"))
    a = ap.parse_args()
    work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True)
    try:
        bad = check(H, H.translator(a.t5), os.path.abspath(a.compiler), work, H.dependencies(work))
        return (bad + (bench(H, work) if a.bench and not bad else 0)) != 0
    except H.Failed as e:
        print("FAIL kernels: %s" % e); return 1


if __name__ == "__main__":
    sys.exit(main())
