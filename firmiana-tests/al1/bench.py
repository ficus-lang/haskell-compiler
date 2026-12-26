#!/usr/bin/env python3
"""AL-1: cycles:u, instructions:u, seconds and peak RSS of prebuilt programs, interleaved, medians.

  python3 firmiana-tests/al1/bench.py DIR [--rounds 5] [--only a,b] [--variants old,new] [--cpu 3] [--json OUT]
DIR holds PROGRAM.VARIANT executables (old: elmficHead; new: spliced). Every variant's stdout must equal the first one's."""
import argparse, json, os, re, statistics, subprocess
CASES = {"pool-scatter": (["5", "420000"], ""), "rbtree": ([], "10\nrbtree\n420000\n"), "rbtree_ck": ([], "10\nrbtree-ck\n420000\n"),
         "cfold": ([], "10\n16\n"), "cfold100": ([], "100\n16\n"), "bintree": ([], "")}
ap = argparse.ArgumentParser(); ap.add_argument("dir"); ap.add_argument("--rounds", type=int, default=5); ap.add_argument("--only", default="")
ap.add_argument("--variants", default="old,new"); ap.add_argument("--cpu", default="3"); ap.add_argument("--json")
a = ap.parse_args(); vs = a.variants.split(","); ps = [p for p in CASES if not a.only or p in a.only.split(",")]
res, ref = {}, {}
print("load at the start", open("/proc/loadavg").read().strip())
for r in range(a.rounds):
    for p in ps:
        args, inp = CASES[p]
        for i in range(len(vs)):
            v = vs[(i + r) % len(vs)]
            exe = os.path.join(a.dir, "%s.%s" % ("cfold" if p == "cfold100" else p, v))
            if not os.path.exists(exe): continue
            q = subprocess.run(["taskset", "-c", a.cpu, "perf", "stat", "-x,", "-e", "cycles:u,instructions:u,cache-misses:u", "--", "/usr/bin/time", "-f", "TIME %e %M", exe] + args,
                               input=inp.encode(), capture_output=True)
            err = q.stderr.decode()
            assert q.returncode == 0, (exe, q.returncode, err[-500:])
            if ref.setdefault(p, q.stdout) != q.stdout: raise SystemExit("%s: output differs" % exe)
            ev = dict((m.group(2), float(m.group(1))) for m in re.finditer(r"^(\d+),,([a-z-]+):u", err, re.M))
            t = re.search(r"TIME ([\d.]+) (\d+)", err)
            res.setdefault((p, v), []).append((ev["cycles"] / 1e9, ev["instructions"] / 1e9, float(t.group(1)), int(t.group(2)) / 1024, ev.get("cache-misses", 0) / 1e6))
print("load at the end  ", open("/proc/loadavg").read().strip())
print("%-13s %-7s %8s %17s %8s %7s %8s %8s" % ("program", "variant", "G cyc", "(min .. max)", "G instr", "s", "RSS MB", "M miss"))
out = {}
for p in ps:
    for v in vs:
        x = res.get((p, v))
        if not x: continue
        m = [statistics.median(c) for c in zip(*x)]; c = [y[0] for y in x]
        out["%s.%s" % (p, v)] = m
        print("%-13s %-7s %8.3f (%6.3f .. %6.3f) %8.3f %7.2f %8.1f %8.1f" % (p, v, m[0], min(c), max(c), m[1], m[2], m[3], m[4]))
if a.json: json.dump(out, open(a.json, "w"), indent=1)
