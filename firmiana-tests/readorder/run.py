#!/usr/bin/env python3
"""READ-ORDER (Firmiana.Mono.ReadOrder; docs/notes/READ-ORDER.md): the reads of a value before the use that consumes it.

  python3 firmiana-tests/readorder/run.py --elm bin/elmficNN --elm-home H

  moves      which functions of Readorder.fmn get moved reads, and how many (FIRMIANA_READORDER_STATS); none in the `n...` functions
  output     expected/readorder.out (Elm 0.19.3) with the pass and with FIRMIANA_NO_READORDER=1, gcc and clang, 0 live objects;
             ASan and UBSan with the pass
  copies     Copies.fmn, 2,000 updates of one vector (or array) for each of five forms: all copy without the pass, none with it (the
             counter of FMN_STATS)
The faults (FIRMIANA_RC_MUTATE=oN, qN) are tested by firmiana-tests/rccheck_faults.py.
"""
import argparse, os, re, shutil, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
os.environ["FMN_STRICT_CHECKS"] = "1"      # CHECK-FALLBACK: a program that a checker refuses is an error

HERE = os.path.dirname(os.path.abspath(__file__))
MOVES = {"mTuple": 1, "mSum": 2, "mCtor": 1, "mGet": 1, "mGetRef": 1, "mDefault": 1, "mRecord": 1, "mField": 2, "mNested": 1, "mCall": 1,
         "mArray": 1, "mTwo": 2, "mCase": 0, "mCrash": 1, "mLog": 1, "mHeld": 1, "mAnd": 1}
# mCase is 0, not 1: REUSE-2B (BorrowCalls) borrows flip's parameter, since no call passes an owned value before the reads move, so
# `flip s` no longer consumes `s` and there is no read to move (FIRMIANA_NO_REUSE_CALLERS=1 gives 1; INTEG-31)
WARN = ["-std=c99", "-pedantic", "-Wall", "-Wextra", "-Wno-unused-function", "-ffp-contract=off"]
SAN = ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL", "-Wno-maybe-uninitialized"]
# the run fails when fewer checks than this are made: compile, one per entry of MOVES (17), off, 4 outputs, 2 of the copies
CHECKS = 25


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    a = ap.parse_args()
    elm = os.path.abspath(a.elm); ok = []; bad = []
    tmp = tempfile.mkdtemp(dir=os.environ.get("TMPDIR"), prefix="readorder-")
    pool = ThreadPoolExecutor(2)

    def say(good, what, detail=""):
        (ok if good else bad).append(what)
        if not good: print("FAIL %s %s" % (what, detail))

    def project(name):
        d = os.path.join(tmp, name); shutil.copytree(HERE, d, ignore=shutil.ignore_patterns("elm-stuff", "run.py")); return d

    def make(d, mod, out, **more):
        env = dict(os.environ, ELM_HOME=a.elm_home, **more)
        return subprocess.run([elm, "make", "src/%s.fmn" % mod, "--output=" + out, "--rc"], cwd=d, env=env, capture_output=True, text=True, timeout=300)

    def run(d, cc, flags, c, exe):
        b = subprocess.run([cc, *WARN, *flags, c, "-o", exe, "-lm"], cwd=d, capture_output=True, text=True)
        if b.returncode or b.stderr: return None, b.stderr[-400:]
        r = subprocess.run([os.path.join(d, exe)], cwd=d, capture_output=True, text=True, timeout=120)
        return (r.stdout, r.stderr) if r.returncode == 0 else (None, "exit %d %s" % (r.returncode, r.stderr[-400:]))

    try:
        d = project("p")
        p = make(d, "Readorder", "on.c", FIRMIANA_READORDER_STATS="1")
        say(p.returncode == 0, "compile", (p.stdout + p.stderr)[-600:])
        got = {}
        for name, n in re.findall(r"^FIRMIANA_READORDER_STATS: author/project:Readorder\.(\S+) (\d+)$", p.stderr, re.M): got[name] = max(got.get(name, 0), int(n))
        for name in sorted(set(MOVES) | set(got)): say(MOVES.get(name) == got.get(name, 0), "moves of " + name, "%s, not %s" % (got.get(name, 0), MOVES.get(name)))
        p = make(d, "Readorder", "off.c", FIRMIANA_READORDER_STATS="1", FIRMIANA_NO_READORDER="1")
        say(p.returncode == 0 and "READORDER_STATS: " not in p.stderr, "off", (p.stdout + p.stderr)[-600:])
        want = open(os.path.join(HERE, "..", "expected", "readorder.out"), encoding="utf-8").read()
        builds = [("gcc", ["-O2", "-DFMN_STATS"], "on.c"), ("clang", ["-O2", "-DFMN_STATS"], "on.c"), ("gcc", ["-O2", "-DFMN_STATS"], "off.c"), ("gcc", SAN, "on.c")]
        for (cc, flags, c), (out, err) in zip(builds, pool.map(lambda t: run(d, t[1][0], t[1][1], t[1][2], "x%d" % t[0]), enumerate(builds))):
            live = "-DFMN_STATS" not in flags or " live 0 " in (err or "")
            say(out == want and live, "output %s %s %s" % (c, cc, flags[0]), err if out is None else "differs" if out != want else "live objects: " + err[-200:])

        shutil.copy(os.path.join(HERE, "copies", "Copies.fmn"), os.path.join(d, "src", "Copies.fmn"))
        res = {}
        for name, env in (("con", {}), ("coff", {"FIRMIANA_NO_READORDER": "1"})):
            p = make(d, "Copies", name + ".c", **env)
            res[name] = run(d, "gcc", ["-O2", "-DFMN_STATS"], name + ".c", name) if p.returncode == 0 else (None, p.stdout + p.stderr)
        say(res["con"][0] is not None and res["con"][0] == res["coff"][0], "copies: output", str(res)[-300:])
        copied = [int((re.search(r"^FMN_STATS: .* copied (\d+)", r[1] or "", re.M) or [0, -1])[1]) for r in (res["con"], res["coff"])]
        say(0 <= copied[0] < 50 and copied[1] >= 5 * 2000, "copies", "%d with the pass, %d without" % tuple(copied))

        ran = len(ok) + len(bad)
        if ran < CHECKS: say(False, "checks", "%d run, at least %d expected" % (ran, CHECKS))

        print("readorder: %d ok, %d failures; copies %d, %d without the pass" % (len(ok), len(bad), *copied))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
