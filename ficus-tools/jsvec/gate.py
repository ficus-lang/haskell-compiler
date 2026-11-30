#!/usr/bin/env python3
"""JS-c3 benchmark gate (docs/JS-VECTOR-DESIGN.md section 6).

  python3 ficus-tools/jsvec/gate.py --elm BIN [--elm-home DIR] [--runs 5] [--only sieve,nbody,bytes] [--keep]

Each program of ficus-tests/jsvec-bench/ is built to C (gcc -O2 -ffp-contract=off) and to JavaScript (--optimize); both run, and the
JavaScript output must equal C's and the hand-written baseline's (ficus-tools/jsvec/baselines/<name>.js). Then the JavaScript build
and the baseline are timed under node, best of --runs, and the ratio Ficus JS / baseline is reported against the note's target.
Times are wall clock minus the best time of an empty node process (the startup), floored at 1 ms.

REPORT ONLY (decided, replaces the ratio clause of Q3): the exit code is 1 only when an output differs, a build is refused or a
program fails; a ratio above its target is printed, never a failure. Last line:
  jsvec-bench: 3 programs, 0 differ; ratios sieve Nx (target 10x), nbody Nx (target 6x), bytes Nx (target 3x)
"""
import argparse, json, os, shutil, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
BENCH = os.path.join(REPO, "ficus-tests", "jsvec-bench")
PROGRAMS = [("sieve", 10), ("nbody", 6), ("bytes", 3)]

# node flags of the Ficus JS run (the baseline always runs plain). n-body: under plain node the JavaScript build runs out of heap
# (measured: 160000 steps reach 1.2 GB, 1e6 steps exceed the default limit; a forced full GC frees it all). V8's on-stack
# replacement of the `run` loop keeps the interpreter frame's registers, so a version from the moment of OSR stays reachable, and
# with it (links run from old to new, docs/JS-VECTOR-DESIGN.md section 1) every later version's handle and undo entry. Without OSR
# it peaks at 66 MB. Reported to the review as a finding of JS-c3; until the runtime bounds what an old version keeps alive, the gate
# measures n-body without OSR.
NODE_FLAGS = {"nbody": ["--no-use-osr"]}


def workspace():
    return os.path.dirname(REPO)


def elm_json():
    return {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}


def run(cmd, cwd, env=None, timeout=600):
    p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)
    return p.returncode, p.stdout, p.stderr


def best(cmd, cwd, runs):
    ts = []
    for _ in range(runs):
        t = time.perf_counter()
        subprocess.run(cmd, cwd=cwd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
        ts.append(time.perf_counter() - t)
    return min(ts)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", help="an ELM_HOME to use as is (default: a fresh copy of elm-home-difftest/0.19.3)")
    ap.add_argument("--runs", type=int, default=5)
    ap.add_argument("--only")
    ap.add_argument("--keep", action="store_true")
    a = ap.parse_args()
    elm = os.path.abspath(a.elm)
    tmp = tempfile.mkdtemp(prefix="jsvec-bench-", dir=os.environ.get("TMPDIR"))
    home = a.elm_home
    if not home:
        home = os.path.join(tmp, "home")
        shutil.copytree(os.path.join(workspace(), "elm-home-difftest", "0.19.3"), os.path.join(home, "0.19.3"))
    env = dict(os.environ, ELM_HOME=home, FICUS_HOME=home)
    cc = os.environ.get("CC", "gcc")
    only = set(a.only.split(",")) if a.only else None
    startup = best(["node", "-e", ""], tmp, a.runs)
    print("node startup %.1f ms (subtracted)" % (startup * 1000))
    bad, ratios = 0, []
    for name, target in PROGRAMS:
        if only and name not in only:
            continue
        d = os.path.join(tmp, name)
        os.makedirs(os.path.join(d, "src"))
        shutil.copy(os.path.join(BENCH, name + ".fic"), os.path.join(d, "src", "Main.fic"))
        json.dump(elm_json(), open(os.path.join(d, "elm.json"), "w"))
        base = os.path.join(HERE, "baselines", name + ".js")
        problems = []
        rc, o, e = run([elm, "make", "src/Main.fic", "--output=x.c"], d, env)
        if rc != 0:
            problems.append("C build refused: " + (o + e)[-400:])
        rc2, o2, e2 = run([elm, "make", "src/Main.fic", "--optimize", "--output=x.js"], d, env)
        if rc2 != 0:
            problems.append("JS build refused: " + (o2 + e2)[-400:])
        if not problems:
            rc, o, e = run([cc, "-std=c99", "-w", "-O2", "-ffp-contract=off", "x.c", "-o", "x", "-lm"], d)
            if rc != 0:
                problems.append("cc: " + e[-400:])
        if not problems:
            outs = {}
            flags = NODE_FLAGS.get(name, [])
            for k, cmd in (("c", ["./x"]), ("js", ["node"] + flags + ["x.js"]), ("baseline", ["node", base])):
                rc, o, e = run(cmd, d)
                if rc != 0:
                    problems.append("%s exit %d: %s" % (k, rc, (o + e)[-300:]))
                outs[k] = o
            if not problems:
                if outs["js"] != outs["c"]:
                    problems.append("JS output %r differs from C %r" % (outs["js"][-200:], outs["c"][-200:]))
                if outs["baseline"] != outs["c"]:
                    problems.append("baseline output %r differs from C %r" % (outs["baseline"][-200:], outs["c"][-200:]))
        if problems:
            bad += 1
            print("DIFF %s: %s" % (name, " | ".join(problems)))
            ratios.append("%s - (target %dx)" % (name, target))
            continue
        tj = max(best(["node"] + flags + ["x.js"], d, a.runs) - startup, 0.001)
        tb = max(best(["node", base], d, a.runs) - startup, 0.001)
        tc = best(["./x"], d, a.runs)
        r = tj / tb
        print("%-6s output %s | Ficus JS%s %.0f ms, baseline %.0f ms, C %.0f ms | ratio %.1fx (target %dx)%s"
              % (name, outs["c"].strip().replace("\n", " / "), (" (node " + " ".join(flags) + ")") if flags else "", tj * 1000, tb * 1000, tc * 1000, r, target,
                 "" if r <= target else "  ABOVE TARGET (report only)"))
        ratios.append("%s %.1fx (target %dx)" % (name, r, target))
    if not a.keep:
        shutil.rmtree(tmp, ignore_errors=True)
    else:
        print("kept: " + tmp)
    print("jsvec-bench: %d programs, %d differ; ratios %s" % (len(ratios), bad, ", ".join(ratios)))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
