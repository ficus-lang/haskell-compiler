#!/usr/bin/env python3
"""measure.py DIR CC ROUNDS CASE NAME... -- user instructions and cycles of DIR/CC-NAME, one thread, the programs in turn in each round
(so that load hits all of them alike). CASE: s10, s11, g15, g16, g17. Every count is checked. Prints the least instruction count, and the least,
median and greatest cycles. Run it in ONE scope: systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 3000 .."""
import os, statistics, subprocess, sys
CASES = {"s11": (["-s", "100000000000"], "4118054813"), "g17": (["100000000000000000"], "2623557157654233"),
         "s10": (["-s", "10000000000"], "455052511"), "g15": (["1000000000000000"], "29844570422669"),
         "g16": (["10000000000000000"], "279238341033925")}
d, cc, rounds, case, names = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], sys.argv[5:]
args, want = CASES[case]
got = {n: [] for n in names}
for _ in range(rounds):
    for n in names:
        r = subprocess.run(["perf", "stat", "-x,", "-e", "instructions:u,cycles:u", "%s/%s-%s" % (d, cc, n)] + args,
                           capture_output=True, text=True, env=dict(os.environ, FIC_WORKERS="0", LC_ALL="C"))
        if r.stdout.split()[:1] != [want]: sys.exit("FAIL %s: %r" % (n, r.stdout))
        got[n].append([int(l.split(",")[0]) / 1e9 for l in r.stderr.splitlines() if ":u" in l])
print("%s %s, %d rounds, load %.1f" % (case, cc, rounds, os.getloadavg()[0]))
for n in names:
    c = sorted(x[1] for x in got[n])
    print("  %-14s %7.2f Ginstr  cycles min %6.2f  median %6.2f  max %6.2f" % (n, min(x[0] for x in got[n]), c[0], statistics.median(c), c[-1]), flush=True)
