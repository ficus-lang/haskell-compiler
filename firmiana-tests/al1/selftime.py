#!/usr/bin/env python3
"""AL-1: self-hosted compilers compiling the compiler's own (translated) source, alternating; medians of time and peak memory.

  bash firmiana-tests/gatelock.sh run -x al1-self systemd-run --user --scope -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 3000 \\
    python3 firmiana-tests/al1/selftime.py PROJECT WORK ROUNDS NAME=BINARY NAME=BINARY
PROJECT: the project of a finished e1build (src/Terminal/SelfMain.fmn). Every run has a fresh project and package home."""
import os, re, shutil, statistics, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__)); REPO = os.path.dirname(os.path.dirname(HERE))
sys.path[:0] = [os.path.join(REPO, "firmiana-tools", "t5", "check"), os.path.dirname(HERE)]
import kernels, runtime_cut
proj, work, rounds = sys.argv[1], os.path.abspath(sys.argv[2]), int(sys.argv[3])
bins = [x.split("=", 1) for x in sys.argv[4:]]; rows, texts = {}, {}
for r in range(rounds):
    for name, exe in (bins if r % 2 == 0 else bins[::-1]):
        d = os.path.join(work, "run"); shutil.rmtree(d, ignore_errors=True); os.makedirs(d + "/project")
        shutil.copytree(proj + "/src", d + "/project/src"); shutil.copy(proj + "/elm.json", d + "/project")
        env = dict(os.environ, FIRMIANA_SELFHOST="1", ELM_HOME=kernels.home(d)); env.pop("FIRMIANA_HOME", None)
        load = open("/proc/loadavg").read().split()[0]
        q = subprocess.run(["perf", "stat", "-x", ";", "-e", "cycles:u,instructions:u", "-o", d + "/perf", "--", "/usr/bin/time", "-f", "%e %U %S %M", "-o", d + "/time",
                            exe, "make", "src/Terminal/SelfMain.fmn", "--output=firmiana-e1.c"], cwd=d + "/project", env=env, capture_output=True, text=True)
        if q.returncode: sys.exit("%s: exit %d %s" % (name, q.returncode, (q.stdout + q.stderr)[-800:]))
        ev = {m.group(2): int(m.group(1)) / 1e9 for m in re.finditer(r"^(\d+);;(\w+)", open(d + "/perf").read(), re.M)}
        e, u, s, m = map(float, open(d + "/time").read().split())
        x = (ev["cycles"], ev["instructions"], e, u + s, m / 1024); rows.setdefault(name, []).append(x)
        t = open(d + "/project/firmiana-e1.c", encoding="utf-8").read(); sp = runtime_cut.split(t)
        texts.setdefault(name, set()).add(hash(sp[1]))
        print("round %d %-6s load %s  %.1f G cycles %.1f G instr %.1f s wall %.1f s CPU %.0f MB" % ((r + 1, name, load) + x), flush=True)
for name, _ in bins:
    print("median  %-6s %.1f G cycles %.1f G instr %.1f s wall %.1f s CPU %.0f MB" % ((name,) + tuple(statistics.median(c) for c in zip(*rows[name]))))
print("program text of the C:", "equal in all runs" if len(set().union(*texts.values())) == 1 else "DIFFERS")
