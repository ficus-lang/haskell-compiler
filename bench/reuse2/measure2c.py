#!/usr/bin/env python3
"""REUSE-2 2c: cycles:u and instructions:u of the morphic programs and dict-insert, dict-remove, a base compiler against a new one and each rule of it alone.

    python3 bench/reuse2/measure2c.py --base BIN --new BIN --work DIR [--only a,b] [--rounds 5] [--configs base,new,yield,callers,arms]

Builds first (2 compiles at a time, kept in DIR: --rebuild makes them again), then ROUNDS interleaved rounds, one program at a time;
the median of each is printed, seconds at the median from `perf stat`'s user time. The output must be that of `base`."""
import argparse, os, shutil, statistics, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__)); REPO = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
import measure                                                             # the inputs
K = {"FIRMIANA_NO_REUSE_KEEP": "1"}
Y, C, V = {"FIRMIANA_NO_REUSE_YIELD": "1"}, {"FIRMIANA_NO_REUSE_CALLERS": "1"}, {"FIRMIANA_NO_VOLATILE_ARMS": "1"}
CONFIGS = {"base": {}, "new": {}, "off": {**Y, **C, **V}, "yield": {**C, **V}, "callers": {**Y, **V}, "arms": {**Y, **C}, "nokeep": K, "nocall": {"FIRMIANA_NO_REUSE_CALL": "1"}, "noarms": {"FIRMIANA_NO_REUSE_ARMS": "1"}, "reuse0": {"FIRMIANA_BORROW_REUSE": "0"}}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", required=True); ap.add_argument("--new", required=True); ap.add_argument("--work", required=True)
    ap.add_argument("--only", default="lisp,deriv,rbtree,rbtree_ck,cfold"); ap.add_argument("--rounds", type=int, default=5)
    ap.add_argument("--configs", default="base,new"); ap.add_argument("--rebuild", action="store_true")
    a = ap.parse_args(); a.base, a.new = os.path.abspath(a.base), os.path.abspath(a.new); work = os.path.abspath(a.work); names = a.only.split(","); cfgs = a.configs.split(",")
    home0 = os.path.join(os.path.dirname(REPO), "elm-home-difftest", "0.19.3")

    def build(cfg):
        src, home = os.path.join(work, "src-" + cfg), os.path.join(work, "home-" + cfg)
        if a.rebuild: shutil.rmtree(src, ignore_errors=True)
        if not os.path.isdir(src): shutil.copytree(os.path.join(REPO, "bench", "morphic"), src, ignore=shutil.ignore_patterns("elm-stuff"))
        for x in measure.OTHER:
            if x.startswith(("dict-", "set-")) and not os.path.isdir(os.path.join(src, x)): shutil.copytree(os.path.join(HERE, x), os.path.join(src, x), ignore=shutil.ignore_patterns("elm-stuff"))
        if not os.path.isdir(home): subprocess.run(["cp", "-r", "--reflink=auto", home0, home], check=True)
        for n in names:
            exe = os.path.join(work, n + "-" + cfg)
            if os.path.exists(exe) and not a.rebuild: continue
            p = subprocess.run([a.base if cfg == "base" else a.new, "make", "src/Main.fmn", "--optimize", "--output=" + exe], cwd=os.path.join(src, n),
                               env=dict(os.environ, ELM_HOME=home, **CONFIGS[cfg]), capture_output=True, text=True)
            if p.returncode: sys.exit("%s %s: compile failed\n%s" % (n, cfg, (p.stdout + p.stderr)[-800:]))
    with ThreadPoolExecutor(2) as ex: list(ex.map(build, cfgs))
    print("load %s" % open("/proc/loadavg").read().split()[0]); bad = 0
    for n in names:
        stdin = os.path.join(work, n + ".stdin"); open(stdin, "wb").close() if n in measure.OTHER else measure.morphic_stdin(n, stdin)
        vals = {c: [] for c in cfgs}; outs = {}
        for _ in range(a.rounds):
            for c in cfgs:
                stat = os.path.join(work, "perf.txt")
                with open(stdin, "rb") as i:
                    p = subprocess.run(["perf", "stat", "-x,", "-e", "cycles:u,instructions:u,task-clock:u", "-o", stat, os.path.join(work, n + "-" + c)], stdin=i, capture_output=True)
                v = {f[2].split(":")[0]: float(f[0]) for f in (l.split(",") for l in open(stat)) if len(f) > 2 and f[0].replace(".", "").isdigit()}
                outs.setdefault(c, p.stdout)
                if p.returncode or outs[c] != outs[cfgs[0]] or p.stdout != outs[c]: print("%s %s: WRONG (exit %d)" % (n, c, p.returncode)); bad += 1
                vals[c].append((v["cycles"] / 1e9, v["instructions"] / 1e9, v["task-clock"] / 1e3))
        med = {c: [statistics.median(x) for x in zip(*vals[c])] for c in cfgs}; b = med[cfgs[0]]
        for c in cfgs:
            m = med[c]
            print("%-10s %-8s %8.3f Gc %+6.2f%%  %8.3f Gi %+6.2f%%  %6.3f s" % (n, c, m[0], (m[0] / b[0] - 1) * 100, m[1], (m[1] / b[1] - 1) * 100, m[2]), flush=True)
    print("load %s; %d problems" % (open("/proc/loadavg").read().split()[0], bad))
    return 1 if bad else 0


if __name__ == "__main__": sys.exit(main())
