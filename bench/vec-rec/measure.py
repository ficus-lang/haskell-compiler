#!/usr/bin/env python3
"""VEC-REC: measure.py DIR ROUNDS PROG[:VARIANT,..]...: user cycles and instructions of DIR/PROG-VARIANT.CC, variants in turn, one pinned thread.
Prints the median of the cycles, the instructions, and both against the original (-o); the outputs must be equal."""
import glob
import os
import statistics
import subprocess
import sys

where, rounds = sys.argv[1], int(sys.argv[2])
progs = [a.split(":")[0] for a in sys.argv[3:]]                      # PROG or PROG:VARIANT,VARIANT
only = {a.split(":")[0]: a.split(":")[1].split(",") for a in sys.argv[3:] if ":" in a}
ARGS = {"nbody": ["2000000"], "riv": ["4000000"], "units": ["20000", "1000"], "lisp": [], "inner": ["set", "40000"]}
EVENTS = "cycles:u,instructions:u,ls_bad_status2.stli_other:u"


def run(exe, args):
    p = subprocess.run(["taskset", "-c", "6", "perf", "stat", "-x,", "-e", EVENTS, exe] + args, stdin=open(where + "/lisp.stdin"), capture_output=True,
                       text=True, check=True, timeout=10)
    rows = [l.split(",") for l in p.stderr.splitlines() if l.count(",") > 3]
    return p.stdout, [float(r[0]) if r[0][0].isdigit() else float("nan") for r in rows]


print("load", os.getloadavg())
for prog in progs:
    for cc in ("gcc", "clang"):
        order = ["o", "a", "b", "ab", "abc", "av", "abv", "abcv", "br", "abcp", "abcpv", "t", "w", "k", "wk", "abk"]
        exes = [(v, "%s/%s-%s.%s" % (where, prog, v, cc)) for v in only.get(prog, order) if os.path.exists("%s/%s-%s.%s" % (where, prog, v, cc))]
        got, outs = {v: [] for v, _ in exes}, set()
        for _ in range(rounds):
            for v, exe in exes:
                out, row = run(exe, ARGS[prog])
                outs.add(out)
                got[v].append(row)
        assert len(outs) == 1, "outputs differ: " + prog
        med = {v: [statistics.median(c) for c in zip(*rows)] for v, rows in got.items()}
        for v, m in med.items():
            print("%-6s %-5s %-8s cycles %7.3f G (%.2f)  instr %7.3f G (%.2f)  stalled forwards %s" % (
                prog, cc, v, m[0] / 1e9, m[0] / med["o"][0], m[1] / 1e9, m[1] / med["o"][1], "%.0f M" % (m[2] / 1e6) if len(m) > 2 else "-"), flush=True)
print("load", os.getloadavg())
