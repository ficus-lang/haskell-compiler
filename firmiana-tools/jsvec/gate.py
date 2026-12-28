#!/usr/bin/env python3
"""JS-c3 benchmark gate (docs/JS-VECTOR-DESIGN.md section 6).

  python3 firmiana-tools/jsvec/gate.py --elm BIN [--elm-home DIR] [--runs 5] [--only sieve,nbody,bytes] [--keep]

Each program of firmiana-tests/jsvec-bench/ is built to C (gcc -O2 -ffp-contract=off) and to JavaScript (--optimize); both run, and the
JavaScript output must equal C's and the hand-written baseline's (firmiana-tools/jsvec/baselines/<name>.js). Then the JavaScript build
and the baseline are timed under node, best of --runs, and the ratio Firmiana JS / baseline is reported against the note's target.
Times are wall clock minus the best time of an empty node process (the startup), floored at 1 ms.

REPORT ONLY (decided, replaces the ratio clause of Q3): the exit code is 1 only when an output differs, a build is refused or a
program fails; a ratio above its target is printed, never a failure. Last line:
  jsvec-bench: 3 programs, 0 differ; ratios sieve Nx (target 10x, peak heap N MB), ...
The JavaScript builds run on plain node (JS-c4: --no-use-osr is no longer needed), and once more with --trace-gc for the peak heap.

JS-c5 (docs/JS-VECTOR-REVIEW.md S3): a build that lacks the typed kernels it must use fails (KERNELS: sieve `fmnVec_u8_set`, n-body
`fmnVec_f64_get` and `fmnVec_f64_set`), so a Firmiana.JsVecElab that stopped renaming cannot pass on equal outputs alone.
JS-c5 (S1): s1.fmn, an exhausted base updated 20,000 times, is built at deep = the family budget and at one store less; both outputs
must equal C, the two times are a REPORT ONLY line:
  s1: exhausted base N ms, one store short N ms (report only)
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
BENCH = os.path.join(REPO, "firmiana-tests", "jsvec-bench")
PROGRAMS = [("sieve", 10), ("nbody", 6), ("bytes", 3)]
KERNELS = {"sieve": ["fmnVec_u8_set"], "nbody": ["fmnVec_f64_get", "fmnVec_f64_set"]}     # JS-c5 (S3): typed kernels the build must call
S1_DEEP = 12500     # s1.fmn: the family budget of a Vector Float of 1e5 elements, max(64, ceil(1e5 * 8 / 64))

# (JS-c4) the memory test: each JavaScript build once more under plain node with --trace-gc; the peak heap is the largest heap size
# a GC line reports before collecting. Before the family cut (docs/JS-VECTOR-DESIGN.md section 6) n-body ran out of heap and the
# sieve kept about 1 GB.


def peak_heap(cmd, cwd):
    """(stdout without the GC lines, peak heap in MB) of one run with --trace-gc"""
    p = subprocess.run(cmd[:1] + ["--trace-gc"] + cmd[1:], cwd=cwd, capture_output=True, text=True, timeout=600)
    peak, out = 0.0, []
    for line in p.stdout.splitlines():
        m = re.search(r"ms: (?:Scavenge|(?:Incremental )?Mark-Compact|Mark-Sweep|Minor Mark-Sweep)[^0-9]*([0-9.]+) \(", line)
        if m:
            peak = max(peak, float(m.group(1)))
        else:
            out.append(line)
    return p.returncode, "\n".join(out) + ("\n" if out else ""), peak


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


def s1_line(elm, env, cc, tmp, runs, startup):
    """JS-c5 (S1): s1.fmn at deep = the budget and one store short; outputs equal C, times report only; 1 on a difference"""
    times, problems = [], []
    for deep in (S1_DEEP, S1_DEEP - 1):
        d = os.path.join(tmp, "s1-%d" % deep)
        os.makedirs(os.path.join(d, "src"))
        src = open(os.path.join(BENCH, "s1.fmn")).read()
        src = src.replace("deep =\n    %d\n" % S1_DEEP, "deep =\n    %d\n" % deep)
        open(os.path.join(d, "src", "Main.fmn"), "w").write(src)
        json.dump(elm_json(), open(os.path.join(d, "elm.json"), "w"))
        rc, o, e = run([elm, "make", "src/Main.fmn", "--output=x.c"], d, env)
        rc2, o2, e2 = run([elm, "make", "src/Main.fmn", "--optimize", "--output=x.js"], d, env)
        if rc or rc2:
            problems.append("build refused at deep %d: %s" % (deep, (o + e + o2 + e2)[-400:]))
            continue
        rc, o, e = run([cc, "-std=c99", "-w", "-O2", "-ffp-contract=off", "x.c", "-o", "x", "-lm"], d)
        if rc:
            problems.append("cc: " + e[-400:])
            continue
        rc, oc, e = run(["./x"], d)
        rc2, oj, e2 = run(["node", "x.js"], d)
        if rc or rc2 or oc != oj:
            problems.append("deep %d: JS %r, C %r" % (deep, (oj + e2)[-200:], (oc + e)[-200:]))
            continue
        times.append(max(best(["node", "x.js"], d, runs) - startup, 0.001))
    if problems:
        print("DIFF s1: " + " | ".join(problems))
        return 1
    print("s1: exhausted base %.0f ms, one store short %.0f ms (report only)" % (times[0] * 1000, times[1] * 1000))
    return 0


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
    env = dict(os.environ, ELM_HOME=home, FIRMIANA_HOME=home)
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
        shutil.copy(os.path.join(BENCH, name + ".fmn"), os.path.join(d, "src", "Main.fmn"))
        json.dump(elm_json(), open(os.path.join(d, "elm.json"), "w"))
        base = os.path.join(HERE, "baselines", name + ".js")
        problems = []
        rc, o, e = run([elm, "make", "src/Main.fmn", "--output=x.c"], d, env)
        if rc != 0:
            problems.append("C build refused: " + (o + e)[-400:])
        rc2, o2, e2 = run([elm, "make", "src/Main.fmn", "--optimize", "--output=x.js"], d, env)
        if rc2 != 0:
            problems.append("JS build refused: " + (o2 + e2)[-400:])
        if not problems:
            js = open(os.path.join(d, "x.js")).read()
            for k in KERNELS.get(name, []):
                if k not in js:
                    problems.append("typed kernel %s missing from the JS build (Firmiana.JsVecElab)" % k)
        if not problems:
            rc, o, e = run([cc, "-std=c99", "-w", "-O2", "-ffp-contract=off", "x.c", "-o", "x", "-lm"], d)
            if rc != 0:
                problems.append("cc: " + e[-400:])
        if not problems:
            outs = {}
            for k, cmd in (("c", ["./x"]), ("js", ["node", "x.js"]), ("baseline", ["node", base])):
                rc, o, e = run(cmd, d)
                if rc != 0:
                    problems.append("%s exit %d: %s" % (k, rc, (o + e)[-300:]))
                outs[k] = o
            if not problems:
                if outs["js"] != outs["c"]:
                    problems.append("JS output %r differs from C %r" % (outs["js"][-200:], outs["c"][-200:]))
                rc, o, peak = peak_heap(["node", "x.js"], d)
                if rc != 0 or o != outs["c"]:
                    problems.append("memory run (node --trace-gc): exit %d, output %r" % (rc, o[-200:]))
                if outs["baseline"] != outs["c"]:
                    problems.append("baseline output %r differs from C %r" % (outs["baseline"][-200:], outs["c"][-200:]))
        if problems:
            bad += 1
            print("DIFF %s: %s" % (name, " | ".join(problems)))
            ratios.append("%s - (target %dx)" % (name, target))
            continue
        tj = max(best(["node", "x.js"], d, a.runs) - startup, 0.001)
        tb = max(best(["node", base], d, a.runs) - startup, 0.001)
        tc = best(["./x"], d, a.runs)
        r = tj / tb
        print("%-6s output %s | Firmiana JS %.0f ms, baseline %.0f ms, C %.0f ms | ratio %.1fx (target %dx) | peak heap %.0f MB%s"
              % (name, outs["c"].strip().replace("\n", " / "), tj * 1000, tb * 1000, tc * 1000, r, target, peak,
                 "" if r <= target else "  ABOVE TARGET (report only)"))
        ratios.append("%s %.1fx (target %dx, peak heap %.0f MB)" % (name, r, target, peak))
    if not only or "s1" in only:
        bad += s1_line(elm, env, cc, tmp, a.runs, startup)
    if not a.keep:
        shutil.rmtree(tmp, ignore_errors=True)
    else:
        print("kept: " + tmp)
    print("jsvec-bench: %d programs, %d differ; ratios %s" % (len(ratios), bad, ", ".join(ratios)))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
