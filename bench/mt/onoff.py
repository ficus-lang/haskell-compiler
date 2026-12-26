#!/usr/bin/env python3
"""onoff.py -- MT-F2: wall time and user cycles of the shared queue, off against on, interleaved. Run it under the exclusive gate lock:

  bash firmiana-tests/gatelock.sh run -x NAME python3 bench/mt/onoff.py DIR [--rounds 10] [--only TEXT] [--ref REF] [--json OUT]

DIR holds countsplit, pagesieve, binarytrees (built with the new runtime) and, when there, NAME-base (the runtime before). Variants: base,
off (FMN_MT_PIN=1), on, rust (bench/ref/primes-rs-safe). Every round runs each variant once, in a rotated order; the outputs are compared.
Medians, and the ratios of on to off and to rust."""
import argparse, json, os, statistics, subprocess, sys, time
W = "/".join(os.path.abspath(__file__).split("/")[:-4])
ap = argparse.ArgumentParser(); ap.add_argument("dir"); ap.add_argument("--rounds", type=int, default=10); ap.add_argument("--only", default="")
ap.add_argument("--ref", default=os.path.join(W, "bench", "ref", "primes-rs-safe")); ap.add_argument("--json")
ap.add_argument("--variants", default="off,on,base,rust"); ap.add_argument("--case", action="append", default=[], help="EXE N ARG...: this program at N workers, in place of the list; no rust"); a = ap.parse_args()
P = lambda n: os.path.join(a.dir, n)
C16, C17, S10, S11 = "279238341033925", "2623557157654233", "455052511", "4118054813"
CASES = []
for n in (8, 1):
    for name, lim, want in (("gourdon-1e16", "1" + "0" * 16, C16), ("gourdon-1e17", "1" + "0" * 17, C17)):
        CASES.append(("%s@%d" % (name, n), n, "countsplit", [lim], [a.ref + "/gourdon/gourdon", str(n)], a.ref + "/in-%s.txt" % name[-4:], want))
    CASES.append(("pagesieve-1e10@%d" % n, n, "pagesieve", ["1" + "0" * 10, "524288", str(n)], [a.ref + "/pagesieve/sieve", "1" + "0" * 10, "524288", str(n)], None, S10))
    CASES.append(("countsplit-s-1e10@%d" % n, n, "countsplit", ["-s", "1" + "0" * 10], None, None, S10))
    CASES.append(("binary-trees-21@%d" % n, n, "binarytrees", ["21"], None, None, None))
if a.case: CASES = [("%s %s@%s" % (c[0], " ".join(c[2:]), c[1]), int(c[1]), c[0], c[2:], None, None, None) for c in map(str.split, a.case)]


def run(cmd, env, stdin):
    st = P("onoff.st")
    f = open(stdin) if stdin else subprocess.DEVNULL
    t = time.perf_counter()
    p = subprocess.run(["perf", "stat", "-x,", "-e", "cycles:u,instructions:u", "-o", st] + cmd, stdin=f, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=dict(os.environ, **env))
    ms = 1000 * (time.perf_counter() - t)
    c = {l.split(",")[2].split(":")[0]: float(l.split(",")[0]) for l in open(st) if l[0].isdigit()}
    return ms, c["cycles"] / 1e9, c["instructions"] / 1e9, p.stdout.decode()


print("load", open("/proc/loadavg").read().strip())
print("| case | variant | wall ms: median | min | max | G cycles: median | G instr. |\n|---|---|--:|--:|--:|--:|--:|")
res = {}
for name, n, exe, args, rust, stdin, want in CASES:
    if a.only and not any(x in name for x in a.only.split(",")): continue
    if not os.path.exists(P(exe)): continue
    vs = {"off": ([P(exe)] + args, {"FMN_WORKERS": str(n), "FMN_MT_PIN": "1"}, None), "on": ([P(exe)] + args, {"FMN_WORKERS": str(n)}, None)}
    if os.path.exists(P(exe + "-base")): vs["base"] = ([P(exe + "-base")] + args, {"FMN_WORKERS": str(n)}, None)
    if rust: vs["rust"] = (rust, {}, stdin)
    keys = [k for k in vs if k in a.variants.split(",")]; got = {k: [] for k in keys}; ref = want
    for r in range(a.rounds):
        for k in keys[r % len(keys):] + keys[:r % len(keys)]:
            m = run(*vs[k]); out = m[3].strip()
            if ref is None: ref = out
            if out.split("\n")[0] != ref.split("\n")[0] or (want is None and out != ref): sys.exit("FAIL %s %s: output %r" % (name, k, out[:200]))
            got[k].append(m[:3])
    med = {k: [statistics.median(x[i] for x in got[k]) for i in range(3)] for k in keys}
    for k in keys:
        w = [x[0] for x in got[k]]
        print("| %s | %s | %.0f | %.0f | %.0f | %.2f | %.2f |" % (name, k, med[k][0], min(w), max(w), med[k][1], med[k][2]))
    print("| %s | on/off%s | %.3f | | | %.3f | |" % (name, "; on/rust" if "rust" in med else "", med["on"][0] / med["off"][0], med["on"][1] / med["off"][1])
          + (" on/rust wall %.3f, cycles %.3f" % (med["on"][0] / med["rust"][0], med["on"][1] / med["rust"][1]) if "rust" in med else "")
          + (" on/base wall %.3f, cycles %.3f" % (med["on"][0] / med["base"][0], med["on"][1] / med["base"][1]) if "base" in med else ""))
    sys.stdout.flush(); res[name] = {"median": med, "runs": got}
if a.json: json.dump(res, open(a.json, "w"), indent=1)
print("load", open("/proc/loadavg").read().strip())
