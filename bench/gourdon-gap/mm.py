#!/usr/bin/env python3
"""mm.py ROUNDS CASE NAME...: gcc-NAME in turn each round (interleaved), one thread, result checked; least instructions,
cycles min / median / max, and ops."""
import os, statistics, subprocess, sys
REF = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))), "bench", "ref", "primes-hs")
CASES = {"g15": (["1000000000000000"], "29844570422669"), "g16": (["10000000000000000"], "279238341033925")}
rounds, case, names = int(sys.argv[1]), sys.argv[2], sys.argv[3:]
args, want = CASES[case]
got = {n: [] for n in names}
for _ in range(rounds):
    for n in names:
        hs = {"hsllvm": "gourdon-llvm15", "hsncg": "gourdon-ncg"}.get(n)
        cmd = ["%s/%s/gourdon" % (REF, hs)] if hs else ["./gcc-" + n] + args
        r = subprocess.run(["perf", "stat", "-x,", "-e", "instructions:u,cycles:u"] + cmd, input=args[0] + "\n" if hs else None,
                           capture_output=True, text=True, env=dict(os.environ, FMN_WORKERS="0", LC_ALL="C"))
        if r.stdout.split()[:1] != [want]: sys.exit("FAIL %s: %r %r" % (n, r.stdout, r.stderr[-300:]))
        got[n].append([int(l.split(",")[0]) / 1e9 for l in r.stderr.splitlines() if ":u" in l])
print("%s, %d rounds, load %.1f" % (case, rounds, os.getloadavg()[0]))
base = statistics.median(sorted(x[1] for x in got[names[0]]))
for n in names:
    c = sorted(x[1] for x in got[n]); m = statistics.median(c)
    print("  %-10s %7.2f Ginstr  cycles %6.2f  (%6.2f-%6.2f)  %+6.1f%%" % (n, min(x[0] for x in got[n]), m, c[0], c[-1], 100 * (m / base - 1)), flush=True)
