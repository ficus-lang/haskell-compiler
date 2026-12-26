#!/usr/bin/env python3
"""perfmeasure.py --gen FIRMIANA --work DIR [--runs 3] [--only test1,dx0] NAME=EXE...
PERF-t5a: instructions (perf stat -e instructions:u), CPU time and peak memory of `make` with each compiler, one after another.

test1  the runner that GEN's `fmn test` writes for firmiana-tests/test1/project, `make <main> --output=runner.c`, cold
dx0    init, the counter to HTML, Hello to .c (as e1smoke.py): cold is the three from a fresh package home, warm the two makes again
The last line per case is the median; with two or more compilers, the ratio to the first one. WORK/perf.json has every run.
Every command runs under systemd-run (MemoryMax=10G, no swap) and timeout."""
import argparse, glob, json, os, shutil, statistics, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
import e1smoke


def run(cmd, cwd, env, log, stdin=None, limit=900):
    """(exit code, instructions, CPU s, peak MB)"""
    with open(log, "w") as f:
        p = subprocess.run(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--",
                            "perf", "stat", "-x", ";", "-e", "instructions:u", "-o", log + ".perf", "--",
                            "/usr/bin/time", "-f", "%U %S %M", "-o", log + ".time", "timeout", str(limit)] + cmd,
                           cwd=cwd, env=env, stdout=f, stderr=subprocess.STDOUT, input=stdin)
    ins = 0
    for line in open(log + ".perf"):
        parts = line.split(";")
        if len(parts) > 2 and parts[2].startswith("instructions"): ins = int(parts[0])
    t = open(log + ".time").read().strip().split("\n")[-1].split()
    return p.returncode, ins, float(t[0]) + float(t[1]), int(t[2]) // 1024


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gen", required=True)
    ap.add_argument("--work", required=True)
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--only", default="test1,dx0")
    ap.add_argument("compilers", nargs="+")
    a = ap.parse_args()
    comps = [(c.split("=")[0], os.path.abspath(c.split("=", 1)[1])) for c in a.compilers]
    work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True)
    only = a.only.split(",")
    results = {}

    if "test1" in only:
        gen = os.path.join(work, "test1-gen")
        if not os.path.isdir(os.path.join(gen, "src")):
            proj = e1smoke.copy_project(os.path.join(ROOT, "firmiana-tests", "test1", "project"), os.path.join(work, "test1-project"))
            rc, _, _, _ = run([os.path.abspath(a.gen), "test", "--seed", "42", "--fuzz", "25"], proj,
                              e1smoke.env_for(e1smoke.fresh_home(os.path.join(work, "home-gen"))), os.path.join(work, "test1-gen.log"))
            shutil.copytree(os.path.join(proj, "elm-stuff", "firmiana-test"), gen, ignore=shutil.ignore_patterns("elm-stuff", "runner"))
            j = json.load(open(os.path.join(gen, "elm.json")))
            j["source-directories"] = ["src" if d.endswith(os.path.join("elm-stuff", "firmiana-test", "src")) else d for d in j["source-directories"]]
            json.dump(j, open(os.path.join(gen, "elm.json"), "w"), indent=4)
        main_file = os.path.relpath(glob.glob(os.path.join(gen, "src", "*.fmn"))[0], gen)

    for i in range(a.runs):  # the compilers take turns, so a change of the machine's load hits them alike
        for name, exe in comps:
            if "test1" in only:
                d = e1smoke.copy_project(gen, os.path.join(work, "test1-" + name))
                env = e1smoke.env_for(e1smoke.fresh_home(os.path.join(work, "home-" + name)))
                r = run([exe, "make", main_file, "--output=runner.c"], d, env, os.path.join(d, "cold.log"))
                results.setdefault(("test1 cold", name), []).append(r)
            if "dx0" in only:
                d = os.path.join(work, "dx0-" + name); shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
                env = e1smoke.env_for(e1smoke.fresh_home(os.path.join(work, "home-dx0-" + name)))
                cold = [run([exe, "init"], d, env, os.path.join(d, "s0.log"), stdin=b"y\n"),
                        run([exe, "make", "src/Main.fmn", "--output=main.html"], d, env, os.path.join(d, "s1.log"))]
                open(os.path.join(d, "src", "Hello.fmn"), "w").write(e1smoke.HELLO)
                cold.append(run([exe, "make", "src/Hello.fmn", "--output=hello.c"], d, env, os.path.join(d, "s2.log")))
                warm = [run([exe, "make", "src/Main.fmn", "--output=main.html"], d, env, os.path.join(d, "w1.log")),
                        run([exe, "make", "src/Hello.fmn", "--output=hello.c"], d, env, os.path.join(d, "w2.log"))]
                for part, rows in (("cold", cold), ("warm", warm)):
                    total = (max(r[0] for r in rows), sum(r[1] for r in rows), sum(r[2] for r in rows), max(r[3] for r in rows))
                    results.setdefault(("dx0 " + part, name), []).append(total)

    json.dump({"%s %s" % k: v for k, v in results.items()}, open(os.path.join(work, "perf.json"), "w"), indent=1)
    bad = 0
    for case in ("test1 cold", "dx0 cold", "dx0 warm"):
        base = None
        for name, _ in comps:
            rows = results.get((case, name))
            if not rows: continue
            ins = statistics.median(r[1] for r in rows); cpu = statistics.median(r[2] for r in rows)
            base = base or ins
            failed = any(r[0] for r in rows); bad += failed
            print("%-10s %-10s %8.3f G instr (%.2fx)  CPU %.2f s  peak %d MB%s" % (
                case, name, ins / 1e9, ins / base, cpu, max(r[3] for r in rows), "  (A STEP FAILED)" if failed else ""), flush=True)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
