#!/usr/bin/env python3
"""AL-1b: cycles:u, instructions:u, seconds and peak RSS of prebuilt programs, single threaded and MT, interleaved, medians.

  bash firmiana-tests/gatelock.sh run -x al1b-bench python3 firmiana-tests/al1b/bench.py DIR [--rounds 5] [--only a,b] [--variants old,al,new]
                                                                                [--workers 1,8] [--json OUT]
DIR holds PROGRAM.VARIANT; old: C of firmianaE1INTEG30 with -DFMN_NO_BITMAP_POOL, al: with the runtime of perf/al2 (AL-1's pool in an ST
program), new: with this tree's (splice.py). Single threaded programs (a case without workers) have one pinned CPU, MT ones one CPU of
each core. Every output must equal the first one's. The table gives each variant against the first two."""
import argparse, json, os, re, statistics, subprocess
CASES = {"bintree": ("bintree", "", ""), "rbtree": ("rbtree", "", "10\nrbtree\n420000\n"), "rbtree_ck": ("rbtree_ck", "", "10\nrbtree-ck\n420000\n"),
         "cfold100": ("cfold", "", "100\n16\n"), "pool-scatter": ("pool-scatter", "5 420000", ""),
         "binary-trees": ("bt", "20", None), "scatter-mt": ("al2", "scatter 8 3 420000", None), "cross": ("al2", "cross 8 3 420000", None)}
ap = argparse.ArgumentParser(); ap.add_argument("dir"); ap.add_argument("--rounds", type=int, default=5); ap.add_argument("--only", default="")
ap.add_argument("--variants", default="old,al,new"); ap.add_argument("--workers", default="1,8"); ap.add_argument("--json")
a = ap.parse_args(); vs = a.variants.split(",")
runs = [(p, w) for p in CASES if not a.only or p in a.only.split(",") for w in (a.workers.split(",") if CASES[p][2] is None else ["-"])]
first = {}
for i in range(os.cpu_count()):
    first.setdefault(open("/sys/devices/system/cpu/cpu%d/topology/thread_siblings_list" % i).read(), i)
cpus = ",".join(map(str, sorted(first.values()))); load = lambda: open("/proc/loadavg").read().strip()
res, ref = {}, {}
print("load at the start", load(), flush=True)
for r in range(a.rounds):
    for p, w in runs:
        prog, args, inp = CASES[p]
        for i in range(len(vs)):
            v = vs[(i + r) % len(vs)]
            # 16 workers: every CPU of the 8 cores
            cpu = "3" if w == "-" else cpus if int(w) <= len(first) else "0-%d" % (os.cpu_count() - 1)
            q = subprocess.run(["taskset", "-c", cpu, "perf", "stat", "-x,", "-e", "cycles:u,instructions:u", "--", "/usr/bin/time", "-f", "TIME %e %M",
                                os.path.join(a.dir, "%s.%s" % (prog, v))] + args.split(), input=(inp or "").encode(), env=dict(os.environ, FMN_WORKERS="1" if w == "-" else w), capture_output=True)
            err = q.stderr.decode()
            assert q.returncode == 0, (p, v, w, q.returncode, err[-500:])
            if ref.setdefault(p, q.stdout) != q.stdout: raise SystemExit("%s.%s at %s: output differs" % (p, v, w))
            ev = dict((m.group(2), float(m.group(1))) for m in re.finditer(r"^(\d+),,([a-z-]+):u", err, re.M))
            t = re.search(r"TIME ([\d.]+) (\d+)", err)
            res.setdefault((p, w, v), []).append((ev["cycles"] / 1e9, ev["instructions"] / 1e9, float(t.group(1)), int(t.group(2)) / 1024))
print("load at the end  ", load())
print("%-13s %2s %-6s %8s %19s %8s %7s %7s  %s" % ("program", "w", "variant", "G cyc", "(min .. max)", "G instr", "s", "RSS MB", "cycles, instr. against " + " and ".join(vs[:2])))
out = {}
for p, w in runs:
    for v in vs:
        x = res[(p, w, v)]; m = [statistics.median(c) for c in zip(*x)]; c = [y[0] for y in x]
        out["%s.%s.%s" % (p, w, v)] = m
        rel = "  ".join("%+6.1f%% %+6.1f%%" % tuple(100 * (m[k] / out["%s.%s.%s" % (p, w, b)][k] - 1) for k in (0, 1)) for b in vs[:vs.index(v)][:2])
        print("%-13s %2s %-6s %8.3f (%7.3f .. %7.3f) %8.3f %7.2f %7.1f  %s" % (p, w, v, m[0], min(c), max(c), m[1], m[2], m[3], rel))
if a.json: json.dump(out, open(a.json, "w"), indent=1)
