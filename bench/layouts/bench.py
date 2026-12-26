#!/usr/bin/env python3
"""Compare the builds of build.py over their layouts. See README.md.

bench.py DIR CASES.json VARIANT ... [--rounds 3] [--only CASE,...] [--cpu 3] [--json OUT]

VARIANT is the part of the build's name between PROGRAM and K; the first one is the base."""
import argparse, glob, json, os, random, re, statistics as st, subprocess, sys, time

ap = argparse.ArgumentParser(usage=__doc__)
ap.add_argument("dir")
ap.add_argument("cases")
ap.add_argument("variants", nargs="+")
ap.add_argument("--rounds", type=int, default=3)
ap.add_argument("--only")
ap.add_argument("--cpu", default="3", help="the core for cases with one worker")
ap.add_argument("--json")
A = ap.parse_args()
here = os.path.dirname(os.path.abspath(A.cases))
cases = json.load(open(A.cases))
if A.only:
    cases = {n: cases[n] for n in A.only.split(",")}
cores = {}  # the first thread of each core
for i in range(os.cpu_count()):
    cores.setdefault(open("/sys/devices/system/cpu/cpu%d/topology/thread_siblings_list" % i).read(), str(i))
ALL = ",".join(cores.values())


def run(name, case, exe):
    """cycles and instructions (user, 1e9) and the output without its times"""
    workers = case.get("workers", 1)
    inp = open(os.path.join(here, case["stdin"]), "rb").read() if "stdin" in case else case.get("input", "").encode()
    q = subprocess.run(["taskset", "-c", ALL if workers > 1 else A.cpu, "perf", "stat", "-x,", "-e", "cycles:u,instructions:u", "--", exe]
                       + case.get("args", []), input=inp, capture_output=True,
                       env=dict(os.environ, FMN_WORKERS=str(workers), **case.get("env", {})))
    e = dict((m[2], int(m[1]) / 1e9) for m in re.finditer(r"^(\d+),,([a-z]+):u", q.stderr.decode(), re.M))
    if q.returncode or len(e) != 2:
        sys.exit("%s: %s: exit %d\n%s" % (name, exe, q.returncode, q.stderr.decode()[-500:]))
    return e["cycles"], e["instructions"], re.sub(rb"[\d.]+ ?(ms|s)\b", b"", q.stdout)


raw = []
print("load %.1f" % os.getloadavg()[0], flush=True)
for name, case in cases.items():
    t0, res, ref = time.time(), {}, None
    exes = {v: sorted(glob.glob("%s/%s.%s.[0-9]*" % (glob.escape(A.dir), case["program"], v)), key=lambda p: int(p.rsplit(".", 1)[1])) for v in A.variants}
    if len({len(x) for x in exes.values()}) != 1 or not exes[A.variants[0]]:
        sys.exit("%s: layouts missing: %s" % (name, {v: len(x) for v, x in exes.items()}))
    K = len(exes[A.variants[0]])
    for r in range(A.rounds):
        order = [(v, k) for k in range(K) for v in A.variants]
        random.Random(r).shuffle(order)
        for v, k in order:
            cyc, ins, out = run(name, case, exes[v][k])
            if ref is None:
                ref = out
            if out != ref:
                sys.exit("%s: %s: the output differs" % (name, exes[v][k]))
            res.setdefault((v, k), []).append((cyc, ins))
            raw.append([name, v, k, r, cyc, ins])
    base = None
    for v in A.variants:
        c = [min(x[0] for x in res[v, k]) for k in range(K)]
        i = st.median(min(x[1] for x in res[v, k]) for k in range(K))
        m = st.median(c)
        base = base or (m, i)
        print("%-16s %-12s median %8.3f %+5.1f%%  spread %4.1f%%  instr %8.3f %+5.1f%%  layouts %s" % (
            name, v, m, 100 * (m / base[0] - 1), 100 * (max(c) / min(c) - 1), i, 100 * (i / base[1] - 1), " ".join("%.3f" % x for x in c)), flush=True)
    print("  (%.0f s, load %.1f)" % (time.time() - t0, os.getloadavg()[0]), flush=True)
if A.json:
    json.dump(raw, open(A.json, "w"))
