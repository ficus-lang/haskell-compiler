#!/usr/bin/env python3
"""batch.py -- GG-PLAN measurements, interleaved, in one run. Run it under the exclusive gate lock:

  bash firmiana-tests/gatelock.sh run -x ggplan python3 bench/gg-plan/batch.py DIR [--rounds 5] [--json OUT]

DIR holds countsplit-before, countprimes-before (bench/gourdon at the base commit) and countplan, countprimes (this branch), all
built with the same compiler. Rust: bench/ref/primes-rs-safe/gourdon/gourdon (threads as argument, the limit on stdin).

  1. Farm's window, unsplit, 8 workers: 24 (before), 48, 64, 128, no limit; wall time, user cycles, peak RSS.
  2. The best window (least sum over both sizes of wall time relative to before) is then used in "both".
     8 workers: before, window, plan (-k 4, window 24), plan-k8, both (-k 4, best window), both-k8, rust.
     1 worker: before, plan, rust; one thread: countprimes before and after (cycles: the 1% rule).
  3. One thread, -T -W 8: the longest piece and the cost of the cutting, for -k 4 and -k 8.
Every round runs each variant once, in a rotated order; every output is checked against the known count. Medians."""
import argparse, json, os, statistics, subprocess, sys, time
W = "/".join(os.path.abspath(__file__).split("/")[:-4])
ap = argparse.ArgumentParser(); ap.add_argument("dir"); ap.add_argument("--rounds", type=int, default=5); ap.add_argument("--json")
ap.add_argument("--ref", default=os.path.join(W, "bench", "ref", "primes-rs-safe")); a = ap.parse_args()
P = lambda n: os.path.join(a.dir, n)
SIZES = (("1e16", "1" + "0" * 16, "279238341033925"), ("1e17", "1" + "0" * 17, "2623557157654233"))
RUST = os.path.join(a.ref, "gourdon", "gourdon")


def run(cmd, env, stdin):
    st, tm = P("batch.st"), P("batch.tm")
    f = open(stdin) if stdin else subprocess.DEVNULL
    t = time.perf_counter()
    p = subprocess.run(["perf", "stat", "-x,", "-e", "cycles:u,instructions:u", "-o", st, "/usr/bin/time", "-f", "%M", "-o", tm] + cmd,
                       stdin=f, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=dict(os.environ, **env))
    ms = 1000 * (time.perf_counter() - t)
    c = {l.split(",")[2].split(":")[0]: float(l.split(",")[0]) for l in open(st) if l[0].isdigit()}
    rss = int(open(tm).read().split()[-1]) / 1024
    return ms, c["cycles"] / 1e9, c["instructions"] / 1e9, rss, p.stdout.decode().strip()


def measure(title, size, variants, rounds):
    name, lim, want = size
    keys = list(variants); got = {k: [] for k in keys}
    for r in range(rounds):
        for k in keys[r % len(keys):] + keys[:r % len(keys)]:
            cmd, env, stdin = variants[k]
            m = run(cmd, env, stdin)
            if m[4].split("\n")[0] != want:
                sys.exit("FAIL %s %s %s: output %r" % (title, name, k, m[4][:200]))
            got[k].append(m[:4])
    med = {k: [statistics.median(x[i] for x in got[k]) for i in range(4)] for k in keys}
    base = med[keys[0]]
    for k in keys:
        w = [x[0] for x in got[k]]
        rel = " %.3f | %.3f" % (med[k][0] / base[0], med[k][1] / base[1])
        rr = " %.3f" % (med[k][0] / med["rust"][0]) if "rust" in med else ""
        print("| %s %s | %s | %.0f | %.0f-%.0f | %.2f | %.0f |%s |%s |" % (title, name, k, med[k][0], min(w), max(w), med[k][1], med[k][3], rel, rr))
    sys.stdout.flush()
    return med, got


def fmn(exe, args, n):
    return ([P(exe)] + args + [None], {"FMN_WORKERS": str(n)}, None)


def with_limit(v, lim):
    cmd, env, stdin = v
    return ([lim if x is None else x for x in cmd], env, stdin)


print("load", open("/proc/loadavg").read().strip())
res = {}
hdr = "| case | variant | wall ms median | min-max | G cycles | peak MB | wall / first | cycles / first | wall / rust |\n|---|---|--:|--:|--:|--:|--:|--:|--:|"
print("## 1. window, unsplit, 8 workers\n" + hdr)
wins = {"before": fmn("countsplit-before", [], 8)}
for w in (48, 64, 128, 0):
    wins["w%d" % w if w else "nolimit"] = fmn("countplan", ["-u", "-w", str(w)], 8)
score = {k: 0.0 for k in wins}
for s in SIZES:
    med, got = measure("window", s, {k: with_limit(v, s[1]) for k, v in wins.items()}, a.rounds)
    res["window " + s[0]] = {"median": med, "runs": got}
    for k in wins:
        score[k] += med[k][0] / med["before"][0]
best = min(score, key=score.get)
bw = {"before": "24", "nolimit": "0"}.get(best, best[1:])
print("best window:", best, "(-w %s)" % bw)

print("\n## 2. before, window, planner, both\n" + hdr)
for s in SIZES:
    rust8 = ([RUST, "8"], {}, os.path.join(a.ref, "in-%s.txt" % s[0]))
    v8 = {"before": fmn("countsplit-before", [], 8), "window": fmn("countplan", ["-u", "-w", bw], 8),
          "plan": fmn("countplan", [], 8), "plan-k8": fmn("countplan", ["-k", "8"], 8),
          "both": fmn("countplan", ["-w", bw], 8), "both-k8": fmn("countplan", ["-k", "8", "-w", bw], 8)}
    v8 = {k: with_limit(v, s[1]) for k, v in v8.items()}; v8["rust"] = rust8
    med, got = measure("8 workers", s, v8, a.rounds)
    res["8 " + s[0]] = {"median": med, "runs": got}
for s in SIZES:
    v1 = {"before": fmn("countsplit-before", [], 1), "plan": fmn("countplan", [], 1), "both": fmn("countplan", ["-w", bw], 1),
          "countprimes-before": fmn("countprimes-before", [], 0), "countprimes": fmn("countprimes", [], 0)}
    v1 = {k: with_limit(v, s[1]) for k, v in v1.items()}; v1["rust"] = ([RUST, "1"], {}, os.path.join(a.ref, "in-%s.txt" % s[0]))
    med, got = measure("1 worker", s, v1, max(3, a.rounds - 2))
    res["1 " + s[0]] = {"median": med, "runs": got}

print("\n## 3. pieces, one thread, planned for 8 workers")
for s in SIZES:
    for k in ("4", "8"):
        out = subprocess.run([P("countplan"), "-T", "-W", "8", "-k", k, s[1]], stdout=subprocess.PIPE, env=dict(os.environ, FMN_WORKERS="0")).stdout.decode()
        print("%s -k %s:\n  %s" % (s[0], k, out.strip().replace("\n", "\n  ")))
        res["pieces %s k%s" % (s[0], k)] = out
if a.json: json.dump(res, open(a.json, "w"), indent=1)
print("load", open("/proc/loadavg").read().strip())
