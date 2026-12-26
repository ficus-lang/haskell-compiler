#!/usr/bin/env python3
"""jsset.py --dir DIR --compiler BIN [--only ann-a,ann-b] -- the cases of the set [js] of benchtime.txt (BENCH-PREP).

The 13 programs of firmiana-tests/bench/ann.py (docs/BENCH-ANN.md), each as four rows: elm-js (bin/elm0193 --optimize),
firmiana-js, firmiana-wasm and firmiana-native, built by ann.py's own code. Writes DIR/cases.json: {"ann-NAME": [case, ...]}.
The expected output of all four rows is what the Elm build prints, after it is checked against targets/golden. Runs are
pinned to two CPUs as in ann.py (node uses more than one thread)."""
import argparse, json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(REPO, "firmiana-tests", "bench"))
sys.dont_write_bytecode = True
import ann
import threads

LEGS = [("elm", "elm-js"), ("fmnjs", "firmiana-js"), ("wasm", "firmiana-wasm"), ("native", "firmiana-native")]


def programs():
    """[(row name, suite dir, main, [suite entries])] as ann.py's suite()"""
    with open(os.path.join(ann.TARGETS, "suite.json")) as f:
        cfg = json.load(f)
    groups = {}
    for t in cfg["tests"]:
        groups.setdefault((t["elm"]["dir"], t["elm"]["main"]), []).append(t["name"])
    return [(ann.LABEL.get(n[0], n[0]), d, main, n) for (d, main), n in groups.items()]


def cases(out, compiler, only):
    os.environ["TMPDIR"] = os.environ["CLAUDE_CODE_TMPDIR"] = out     # this process only: ann.Bench builds in here
    a = argparse.Namespace(elm=os.path.join(ann.WORK_ROOT, "bin", "elm0193"), firmiana=compiler, wait_minutes=0, cpus="", runs=1)
    bench = ann.Bench(a)
    pin = sorted(threads.cpus(2))
    res = {}
    for name, d, main, entries in programs():
        group = "ann-" + name
        if only and group not in only:
            continue
        module = os.path.splitext(os.path.basename(main))[0]
        proj = bench.project(os.path.join(ann.TARGETS, "elm", d), "suite-" + d)
        cmds, _ = bench.build(proj, module, LEGS)
        p = subprocess.run(cmds["elm"], capture_output=True, env=bench.env, timeout=900)
        lines = [l[:-4] if l.endswith(": ()") else l for l in p.stdout.decode("utf-8").split("\n")][:-1]
        if p.returncode or lines != bench.golden(entries[0]):
            raise ann.Failed("%s: the Elm build does not print targets/golden/%s.txt" % (name, entries[0]))
        expect = os.path.join(out, group + ".out")
        with open(expect, "wb") as f:
            f.write(p.stdout)
        res[group] = [{"name": "%s-%s" % (group, leg), "cmd": cmds[key], "expect_file": expect, "cpus": pin}
                      for key, leg in LEGS]
        print("jsset: built %s" % group, flush=True)
    missing = set(only or []) - set(res)
    if missing:
        raise ann.Failed("no such program: %s" % ", ".join(sorted(missing)))
    return res


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dir", required=True)
    ap.add_argument("--compiler", required=True)
    ap.add_argument("--only")
    a = ap.parse_args()
    out = os.path.abspath(a.dir)
    os.makedirs(out, exist_ok=True)
    try:
        res = cases(out, os.path.abspath(a.compiler), a.only.split(",") if a.only else None)
    except (ann.Failed, OSError, subprocess.TimeoutExpired) as e:
        print("jsset: FAILED %s" % e)
        return 1
    with open(os.path.join(out, "cases.json"), "w") as f:
        json.dump(res, f, indent=1)
    return 0


if __name__ == "__main__":
    sys.exit(main())
