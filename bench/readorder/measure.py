#!/usr/bin/env python3
"""READ-ORDER: cycles:u, instructions:u and seconds of the repro shared-read-order and of bench/morphic unify, with the pass and with
FIRMIANA_NO_READORDER=1 (the C of the base), ROUNDS interleaved rounds, medians. One program at a time, pinned; the load is printed.

  bash firmiana-tests/gatelock.sh run -x readorder-bench python3 bench/readorder/measure.py --elm ELM --elm-home H --repro DIR --unify-stdin FILE --work W
"""
import argparse, os, re, shutil, statistics, subprocess, sys, time
ap = argparse.ArgumentParser()
for x in ("elm", "elm-home", "repro", "unify-stdin", "work"): ap.add_argument("--" + x, required=True)
ap.add_argument("--rounds", type=int, default=5); ap.add_argument("--cpu", default="3")
a = ap.parse_args(); R = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..")); W = a.work; shutil.rmtree(W, ignore_errors=True); os.makedirs(W)
CAP = ["systemd-run", "--quiet", "--user", "--scope", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--"]
ign = shutil.ignore_patterns("elm-stuff")
shutil.copytree(a.repro, W + "/sro", ignore=ign); shutil.copytree(R + "/bench/morphic/unify", W + "/unify", ignore=ign); shutil.copytree(R + "/bench/morphic/common", W + "/common", ignore=ign)
exes = {}
for prog in ("sro", "unify"):
    for kind, env in (("base", {"FIRMIANA_NO_READORDER": "1"}), ("pass", {})):
        c, exe = "%s/%s-%s.c" % (W, prog, kind), "%s/%s-%s" % (W, prog, kind)
        subprocess.run(CAP + ["timeout", "300", os.path.abspath(a.elm), "make", "src/Main.fmn", "--rc", "--output=" + c], cwd=W + "/" + prog, env=dict(os.environ, ELM_HOME=a.elm_home, **env), check=True, stdout=subprocess.DEVNULL)
        subprocess.run(["gcc", "-std=c99", "-ffp-contract=off", "-O2", "-mpopcnt", "-w", c, "-o", exe, "-lm", "-lpthread"], check=True); exes[prog, kind] = exe
text = open(a.unify_stdin).read(); head, rest = text.split("\n", 1); open(W + "/u11", "w").write("11\n" + rest); open(W + "/u1", "w").write("1\n" + rest)
JOBS = {"repro 20000": [("sro", ["20000"], None)], "unify, 11 repetitions": [("unify", [], W + "/u11")], "unify, 1 repetition": [("unify", [], W + "/u1")]}
def once(exe, args, stdin):
    t = time.time()
    p = subprocess.run(["taskset", "-c", a.cpu, "perf", "stat", "-x,", "-e", "cycles:u,instructions:u", exe, *args], stdin=open(stdin) if stdin else subprocess.DEVNULL, capture_output=True, text=True)
    s = time.time() - t
    if p.returncode: sys.exit(p.stderr)
    n = {m.group(2): int(m.group(1)) for m in re.finditer(r"^(\d+),[^,]*,(cycles|instructions):u", p.stderr, re.M)}
    return p.stdout, n["cycles"] / 1e9, n["instructions"] / 1e9, s
print("load before: %.2f %.2f %.2f" % os.getloadavg()); res = {}
for r in range(a.rounds):
    for name, runs in JOBS.items():
        for prog, args, stdin in runs:
            outs = []
            for kind in ("base", "pass") if r % 2 == 0 else ("pass", "base"):
                o, *v = once(exes[prog, kind], args, stdin); outs.append(o); res.setdefault((name, kind), []).append(v)
            if outs[0] != outs[1]: sys.exit("the outputs of %s differ" % name)
print("load after: %.2f %.2f %.2f; %d rounds, medians; outputs equal" % (*os.getloadavg(), a.rounds))
med = {k: [statistics.median(x) for x in zip(*v)] for k, v in res.items()}
for kind in ("base", "pass"): med["unify, one repetition ((11 - 1) / 10)", kind] = [(x - y) / 10 for x, y in zip(med["unify, 11 repetitions", kind], med["unify, 1 repetition", kind])]
print("%-42s %-5s %10s %10s %9s" % ("", "", "G cycles", "G instr", "seconds"))
for (name, kind), v in med.items(): print("%-42s %-5s %10.5f %10.5f %9.4f" % (name, kind, *v))
