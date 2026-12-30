#!/usr/bin/env python3
"""ALIAS-1: what the marks and the flag cost the self-hosted compiler, in instructions.

  python3 firmiana-tests/alias/selfcost.py --work WORK --elm-home H [--runs 3] [--also NAME=BIN]
                                                                 WORK: a finished work directory of t5/e1build.py

Its parts compiled again, by e1build's own command: `before` without the marks FMN_ALIAS and with -fstrict-aliasing, `marks` with the marks and
-fstrict-aliasing; `both` is the executable that e1build made. Each compiles bench/clbg/n-body to C (perf stat, instructions:u, the least of the runs, after
one run that fills the package cache); the C must be the same. Needs about as much memory as e1build's step gcc: under the exclusive lock.
--also (INTEG-41): another self-hosted compiler, counted in the same rounds on the same input; its C may differ."""
import argparse, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
from run import MARK                     # before t5/, which has a run.py too
sys.path.insert(0, os.path.join(ROOT, "firmiana-tests", "t5"))
import e1build


def variant(work, name, strip):
    d = os.path.join(work, "cost-" + name)
    shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    parts = os.path.join(d, "firmiana-e1.parts")
    shutil.copytree(os.path.join(work, "project", "firmiana-e1.parts"), parts)
    if strip:
        n = 0
        for f in os.listdir(parts):
            p = os.path.join(parts, f)
            if not f.endswith((".c", ".h")): continue
            text = open(p, encoding="utf-8", errors="surrogateescape").read()
            if MARK in text:
                open(p, "w", encoding="utf-8", errors="surrogateescape").write(text.replace(MARK, "#  define FMN_ALIAS\n")); n += 1
        if not n: sys.exit("FAIL selfcost: the definition of FMN_ALIAS is in no part")
    cmd = e1build.compile_command(d, "-O2", ["-fstrict-aliasing"], os.path.join(work, "t5_assets.c"), False)
    rc, cpu, mb, wall = e1build.timed(cmd, d, dict(os.environ), os.path.join(d, "gcc.log"), 7200)
    print("selfcost: build %s: exit %d, CPU %.0f s, peak %d MB, elapsed %.0f s" % (name, rc, cpu, mb, wall), flush=True)
    if rc: sys.exit("FAIL selfcost: " + open(os.path.join(d, "gcc.log"), errors="replace").read()[-1500:])
    return os.path.join(d, "firmiana-e1")


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--work", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--also", action="append", default=[], metavar="NAME=BIN")
    a = ap.parse_args()
    work = os.path.abspath(a.work)
    # -fstrict-aliasing comes after the flags of ccflags.py, so it wins
    exes = [("before", variant(work, "before", True)), ("marks", variant(work, "marks", False)), ("both", os.path.join(work, "project", "firmiana-e1"))]
    also = [(n, os.path.abspath(b)) for n, b in (x.split("=", 1) for x in a.also)]
    exes += also
    proj = os.path.join(work, "cost-program"); shutil.rmtree(proj, ignore_errors=True)
    shutil.copytree(os.path.join(ROOT, "bench", "clbg"), proj, ignore=shutil.ignore_patterns("elm-stuff"))
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home))
    got = {}
    for i in range(a.runs + 1):
        for name, exe in exes:
            d = os.path.join(proj, "n-body"); shutil.rmtree(os.path.join(d, "elm-stuff"), ignore_errors=True)
            p = subprocess.run(["perf", "stat", "-x,", "-e", "instructions:u", "-o", os.path.join(work, "perf.txt"), exe, "make", "src/Main.fmn", "--output=x.c", "--optimize"], cwd=d, env=env,
                               capture_output=True, text=True, timeout=600)
            if p.returncode: sys.exit("FAIL selfcost: %s: %s" % (name, (p.stdout + p.stderr)[-800:]))
            n = int([l for l in open(os.path.join(work, "perf.txt")) if "instructions" in l][0].split(",")[0])
            if i: got.setdefault(name, []).append((n, open(os.path.join(d, "x.c"), "rb").read()))
    base = min(n for n, _ in got["before"])
    for name, rs in got.items(): print("selfcost: %-6s %15d instructions  %+.2f%%" % (name, min(n for n, _ in rs), 100.0 * min(n for n, _ in rs) / base - 100))
    for name, _ in also: print("selfcost: both against %s: %+.2f%% instructions" % (name, 100.0 * min(n for n, _ in got["both"]) / min(n for n, _ in got[name]) - 100))
    same = len({c for name, rs in got.items() if name not in dict(also) for _, c in rs}) == 1
    print("selfcost: the same C from all three" if same else "FAIL selfcost: the C differs")
    return 0 if same else 1


if __name__ == "__main__":
    sys.exit(main())
