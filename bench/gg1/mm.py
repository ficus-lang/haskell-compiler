#!/usr/bin/env python3
# GG-1 copy of bench/h22-8/mm.py: + the median wall seconds of each name, and case s9 (1e9); GG1-TIME: name hsv2 (Haskell LLVM 15 v2;
# hsllvm is the sieve with popcnt only and the native Gourdon, AVX-512).
"""H22-8 timing: mm.py ROUNDS CASE NAME=EXE ...: each program in turn each round (interleaved), one thread, the count checked;
perf stat cycles:u and instructions:u; median and range of cycles, least instructions, and the ratio to the first name. NAME hsllvm runs
the Haskell LLVM 15 build of bench/hs-sieve (sieve cases, 512 KB pages) or of the user's Gourdon (count cases); EXE is ignored.
Cases: s10 s11 (countsplit -s), g16 g17 (countsplit). Run it under the exclusive gate lock (firmiana-tests/gatelock.sh run -x)."""
import time, os, statistics, subprocess, sys
REF = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))), "bench", "ref", "primes-hs")
CASES = {"s9": ("1000000000", "50847534", True), "s10": ("10000000000", "455052511", True), "s11": ("100000000000", "4118054813", True),
         "g15": ("1000000000000000", "29844570422669", False), "g16": ("10000000000000000", "279238341033925", False),
         "g17": ("100000000000000000", "2623557157654233", False)}
rounds, case = int(sys.argv[1]), sys.argv[2]
progs = [a.split("=", 1) for a in sys.argv[3:]]
arg, want, sieve = CASES[case]
got = {n: [] for n, _ in progs}
for _ in range(rounds):
    for n, exe in progs:
        stdin = None
        if n == "hsv2" and sieve:     # GG1-TIME: the x86-64-v2 builds of PRIME-ISA (popcnt, SSE4.2, no AVX), as bench/roc-primes/perfstat.py runs them
            cmd = [REF + "/pagesieve-llvm15-v2/sieve", arg, "524288", "1", "+RTS", "-V0", "-M6g", "-RTS"]
        elif n == "hsv2":
            cmd = [REF + "/gourdon-llvm15-v2/gourdon", "+RTS", "-qg", "-A64m", "-M6g", "-N1", "-RTS"]; stdin = arg + "\n"
        elif n == "hsllvm" and sieve:
            cmd = [REF + "/pagesieve-llvm15/sieve", arg, "524288", "1", "+RTS", "-qg", "-A64m", "-M6g", "-RTS"]
        elif n == "hsllvm":
            cmd = [REF + "/gourdon-llvm15/gourdon", "+RTS", "-qg", "-A64m", "-M6g", "-RTS"]; stdin = arg + "\n"
        else:
            cmd = [exe] + (["-s", arg] if sieve else [arg])
        t0 = time.perf_counter()
        r = subprocess.run(["perf", "stat", "-x,", "-e", "instructions:u,cycles:u"] + cmd, input=stdin, capture_output=True, text=True,
                           env=dict(os.environ, FMN_WORKERS="0", LC_ALL="C"))
        if r.stdout.split()[:1] != [want]:
            sys.exit("FAIL %s: %r %r" % (n, r.stdout, r.stderr[-300:]))
        got[n].append([int(l.split(",")[0]) / 1e9 for l in r.stderr.splitlines() if ":u" in l] + [time.perf_counter() - t0])
print("%s, %d rounds, load %.1f (1 min) at the end" % (case, rounds, os.getloadavg()[0]))
base = statistics.median(x[1] for x in got[progs[0][0]])
for n, _ in progs:
    c = sorted(x[1] for x in got[n]); m = statistics.median(c)
    print("  %-10s %7.2f Ginstr  cycles %6.2f  (%6.2f-%6.2f)  x%.3f of %s  %.2f s" % (n, min(x[0] for x in got[n]), m, c[0], c[-1], m / base, progs[0][0], statistics.median(x[2] for x in got[n])), flush=True)
