#!/usr/bin/env python3
"""AL-2: cycles:u, instructions:u, wall seconds and peak RSS of prebuilt MT programs at several numbers of workers, interleaved, medians.

  bash firmiana-tests/gatelock.sh run -x al2-bench python3 firmiana-tests/al2/bench.py DIR [--rounds 5] [--workers 1,8] [--only a,b]
                                                                               [--variants old,new] [--json OUT]
DIR holds al2.VARIANT (src/Al2.fmn) and bt.VARIANT (bench/clbg/binary-trees); old: the base's C, new: splice.py's. The threads are pinned
to one CPU of each core. Every output must equal the first one's."""
import argparse, json, os, re, statistics, subprocess
CASES = {"pool-scatter": ("al2", "scatter 8 3 420000"), "rbtree_ck": ("al2", "ck 8 3 420000"), "binary-trees": ("bt", "20"),
         "cross": ("al2", "cross 8 3 420000")}
ap = argparse.ArgumentParser(); ap.add_argument("dir"); ap.add_argument("--rounds", type=int, default=5); ap.add_argument("--only", default="")
ap.add_argument("--variants", default="old,new"); ap.add_argument("--workers", default="1,8"); ap.add_argument("--json")
a = ap.parse_args(); vs = a.variants.split(","); ps = [p for p in CASES if not a.only or p in a.only.split(",")]; ws = a.workers.split(",")
first = {}
for i in range(os.cpu_count()):
    first.setdefault(open("/sys/devices/system/cpu/cpu%d/topology/thread_siblings_list" % i).read(), i)
cpus = ",".join(map(str, sorted(first.values())))
load = lambda: open("/proc/loadavg").read().strip()
res, ref = {}, {}
print("one CPU per core:", cpus, " load at the start", load(), flush=True)
for r in range(a.rounds):
    for p in ps:
        prog, args = CASES[p]
        for w in ws:
            for i in range(len(vs)):
                v = vs[(i + r) % len(vs)]
                q = subprocess.run(["taskset", "-c", cpus, "perf", "stat", "-x,", "-e", "cycles:u,instructions:u", "--", "/usr/bin/time", "-f", "TIME %e %M",
                                    os.path.join(a.dir, "%s.%s" % (prog, v))] + args.split(), env=dict(os.environ, FMN_WORKERS=w), capture_output=True)
                err = q.stderr.decode()
                assert q.returncode == 0, (p, v, w, q.returncode, err[-500:])
                if ref.setdefault(p, q.stdout) != q.stdout: raise SystemExit("%s.%s at %s: output differs" % (p, v, w))
                ev = dict((m.group(2), float(m.group(1))) for m in re.finditer(r"^(\d+),,([a-z-]+):u", err, re.M))
                t = re.search(r"TIME ([\d.]+) (\d+)", err)
                res.setdefault((p, w, v), []).append((ev["cycles"] / 1e9, ev["instructions"] / 1e9, float(t.group(1)), int(t.group(2)) / 1024))
print("load at the end  ", load())
print("%-13s %7s %-7s %8s %19s %8s %7s %8s" % ("program", "workers", "variant", "G cyc", "(min .. max)", "G instr", "s", "RSS MB"))
out = {}
for p in ps:
    for w in ws:
        for v in vs:
            x = res[(p, w, v)]; m = [statistics.median(c) for c in zip(*x)]; c = [y[0] for y in x]
            out["%s.%s.%s" % (p, w, v)] = m
            print("%-13s %7s %-7s %8.3f (%7.3f .. %7.3f) %8.3f %7.2f %8.1f" % (p, w, v, m[0], min(c), max(c), m[1], m[2], m[3]))
if a.json: json.dump(out, open(a.json, "w"), indent=1)
