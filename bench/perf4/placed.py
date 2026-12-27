#!/usr/bin/env python3
"""placed.py --c DIR --out DIR --only a,b [--rules none,a] [--cc gcc] [-k 6] [--runs 3] [--cpu 5] (BENCH-PERF4)

The variants of measure.py over K code layouts (bench/harness/layouts.py): the median over the layouts of each layout's median
cycles:u, and the spread of the layouts, for a program whose cycles change by 3 to 10% in measure.py.
"""
import argparse, os, statistics, subprocess, sys
import inline, measure
sys.path.insert(0, os.path.join(measure.HERE, "..", "harness"))
import layouts


def main():
    ap = argparse.ArgumentParser(usage=__doc__)
    ap.add_argument("--c", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--only", required=True)
    ap.add_argument("--rules", default="none,a")
    ap.add_argument("--cc", default="gcc")
    ap.add_argument("-k", type=int, default=6)
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--cpu", type=int, default=5)
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    rules = a.rules.split(",")
    path = os.path.join(a.out, "placed.json")
    for name in a.only.split(","):
        exes = {}
        for rule in rules:
            stem = os.path.join(a.out, "%s.%s.L" % (name, rule))
            exes[rule] = ["%s.%d" % (stem, i) for i in range(a.k)]
            if all(os.path.exists(e) for e in exes[rule]):
                continue
            with open(os.path.join(a.c, name + ".c")) as f:
                text = inline.mark(f.read(), rule)[0]
            with open(stem + ".c", "w") as f:
                f.write(text)
            layouts.firmiana_layouts(stem + ".c", name, a.k, stem, lambda cmd: subprocess.run(cmd, check=True), a.cc)
            os.remove(stem + ".c")
        args, stdin = measure.SIZES[name]
        stdin = measure.stdin_file(stdin, a.out)
        got = {r: [[] for _ in range(a.k)] for r in rules}
        for _ in range(a.runs):
            for i in range(a.k):
                for r in rules:
                    got[r][i].append(measure.perf([exes[r][i]] + args, stdin, a.cpu)[1])
        med = {r: [statistics.median(x) for x in v] for r, v in got.items()}
        mid = {r: statistics.median(v) for r, v in med.items()}
        print("| %s | " % name + " | ".join("%s %.3f G, x%.3f, spread %.1f%%" % (
            r, mid[r] / 1e9, mid[r] / mid[rules[0]], 100 * (max(med[r]) - min(med[r])) / mid[r]) for r in rules) + " |", flush=True)
        all_ = measure.load(path)
        all_[name] = got
        measure.save(path, all_)


if __name__ == "__main__":
    main()
