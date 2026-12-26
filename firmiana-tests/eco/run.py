#!/usr/bin/env python3
"""eco/run.py -- the gate steps eco-js and eco-native (GATES-R4b): eco-lang/elm-test-suite (the workspace's compat-eco/) with the
compiler under test, against the checked list of expected failures.

  run.py --target js|native --elm BIN --suite DIR --elm-home H --work DIR [--jobs 2]
  run.py --target js|native --results FILE              (only judge a results file of the suite's runner)

The suite is exported from the commit of eco/suite-commit (another HEAD is refused; its working-tree edits are not used) into --work
and run without network (unshare -rn), with the packages of --elm-home (a private copy, with registry.dat).
eco/expected-failures.tsv: "target<TAB>project/Test<TAB>reason<TAB>id". A failing test that is not listed fails the step, and so
does a listed one that passes, is skipped or is gone. Last line: "eco-TARGET: N pass, L listed failures, S skipped, U unexpected,
T stale".
"""
import argparse, json, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))


def listed(path, target):
    """the list of one target: test -> (reason, id); a malformed line is an error"""
    out, bad = {}, []
    for n, line in enumerate(open(path, encoding="utf-8"), 1):
        line = line.rstrip("\n")
        if not line or line.startswith("#"): continue
        f = line.split("\t")
        if len(f) != 4 or f[0] not in ("js", "native") or not all(x.strip() for x in f):
            bad.append("%s:%d: want target<TAB>test<TAB>reason<TAB>id" % (os.path.basename(path), n)); continue
        if f[0] != target: continue
        if f[1] in out: bad.append("%s:%d: %s listed twice" % (os.path.basename(path), n, f[1]))
        out[f[1]] = (f[2], f[3])
    return out, bad


def judge(report, expect, target):
    """(lines to print, ok)"""
    res = {p + "/" + t: v for p, ts in report["projects"].items() for t, v in ts.items()}
    out, unexpected, stale, known = [], 0, 0, 0
    for name in sorted(res):
        st = res[name]["status"]
        if st == "fail":
            if name in expect: known += 1
            else:
                unexpected += 1
                out.append("FAIL %s: not listed: %s" % (name, res[name].get("reason", "")[:160]))
    for name in sorted(expect):
        st = res[name]["status"] if name in res else "gone"
        if st != "fail":
            stale += 1
            out.append("FAIL %s: listed (%s), but it %s" % (name, expect[name][1], {"pass": "passes", "skip": "is skipped", "gone": "is not in the run"}[st]))
    passed = sum(v["status"] == "pass" for v in res.values())
    skipped = sum(v["status"] == "skip" for v in res.values())
    out.append("eco-%s: %d pass, %d listed failures, %d skipped, %d unexpected, %d stale" % (target, passed, known, skipped, unexpected, stale))
    return out, not (unexpected or stale)


def run(a):
    pin = open(os.path.join(HERE, "suite-commit")).read().split()[0]
    head = subprocess.run(["git", "-C", a.suite, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
    if head != pin: sys.exit("FAIL eco-%s: the suite %s is at %s, firmiana-tests/eco/suite-commit says %s" % (a.target, a.suite, head[:12] or "no commit", pin[:12]))
    shutil.rmtree(a.work, ignore_errors=True)
    suite = os.path.join(a.work, "suite"); os.makedirs(suite)
    tar = subprocess.Popen(["git", "-C", a.suite, "archive", pin, "runner", "tests"], stdout=subprocess.PIPE)
    subprocess.run(["tar", "-x", "-C", suite], stdin=tar.stdout, check=True)
    if tar.wait() != 0: sys.exit("FAIL eco-%s: git archive failed" % a.target)
    elm = os.path.abspath(a.elm)
    json.dump({"default": "firmiana", "compilers": {"firmiana": {"command": elm, "target": a.target}}}, open(os.path.join(suite, "compilers.json"), "w"))
    # the runner gives each compiler .work/NAME/elm-home and copies only package sources there, not registry.dat: give it ours
    home = os.path.join(suite, ".work", "firmiana", "elm-home"); os.makedirs(os.path.dirname(home))
    shutil.copytree(a.elm_home, home, symlinks=True)
    out = os.path.join(a.work, "results.json")
    env = dict(os.environ, ELM_HOME=home, TMPDIR=a.work)
    with open(os.path.join(a.work, "runner.log"), "w") as log:
        subprocess.run(["unshare", "-rn", "--", "node", "runner/run.js", "--compiler", "firmiana", "--jobs", str(a.jobs),
                        "--compile-jobs", str(a.jobs), "--no-cache", "--json", out], cwd=suite, env=env, stdout=log, stderr=log)
    if not os.path.isfile(out):
        sys.exit("FAIL eco-%s: the runner wrote no results:\n%s" % (a.target, open(os.path.join(a.work, "runner.log")).read()[-2000:]))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--target", required=True, choices=["js", "native"]); ap.add_argument("--elm"); ap.add_argument("--suite")
    ap.add_argument("--elm-home"); ap.add_argument("--work"); ap.add_argument("--jobs", type=int, default=2); ap.add_argument("--results")
    ap.add_argument("--list", default=os.path.join(HERE, "expected-failures.tsv"))
    a = ap.parse_args()
    if not a.results and not (a.elm and a.suite and a.elm_home and a.work): ap.error("need --results, or --elm --suite --elm-home --work")
    expect, bad = listed(a.list, a.target)
    lines, ok = judge(json.load(open(a.results or run(a))), expect, a.target)
    for l in ["FAIL " + b for b in bad] + lines: print(l)
    return 0 if ok and not bad else 1


if __name__ == "__main__":
    sys.exit(main())
