#!/usr/bin/env python3
"""e1.py --compiler FIRMIANA --work DIR: the size of the self-hosted compiler's C and the peak memory of running it, with the typed
closure entries of CLO-RET off (FIRMIANA_NO_CLORET=1, or the switch given by --off) and on, from the same translated sources. Run it under the exclusive gate lock:

    bash firmiana-tests/gatelock.sh run -x cr1-e1 python3 bench/clo-ret/e1.py --compiler ABS --work DIR

It builds the HIE files and t5 (as firmiana-tests/t5/fixedpoint_gate.py), translates once (e1build.py, gcc -O1), makes the second C
with the switch off, then lets each of the two executables compile the same project: CPU time, instructions:u and peak memory.
DIR/e1.json has the numbers. Every program runs under systemd-run (MemoryMax=10G, no swap)."""
import argparse, json, os, shutil, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
T5 = os.path.join(ROOT, "firmiana-tests", "t5")
sys.path.insert(0, T5)
sys.path.insert(0, os.path.join(ROOT, "firmiana-tools", "t5", "check"))
import e1build, fixedpoint_gate, kernels


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True)
    ap.add_argument("--work", required=True)
    ap.add_argument("--off", default="FIRMIANA_NO_CLORET", help="the switch that makes the first C (CR-2 and CR-3: FIRMIANA_NO_CLOSLOTS)")
    a = ap.parse_args()
    work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True)
    compiler = os.path.abspath(a.compiler)
    hie, t5 = fixedpoint_gate.build(argparse.Namespace(hie=None, t5=None), work)
    if not hie: return 1
    s1 = os.path.join(work, "stage1")
    rc, out = fixedpoint_gate.run([sys.executable, os.path.join(T5, "e1build.py"), "--compiler", compiler, "--hie", hie,
                                   "--t5", t5, "--work", s1, "--level=-O1"], ROOT, 3000)
    print(out[-3000:], flush=True)
    if rc: return 1
    results = {}

    def step(name, cmd, cwd, env, limit=3000, perf=False):
        log = os.path.join(work, name + ".log")
        stat = os.path.join(work, name + ".perf")
        if perf: cmd = ["perf", "stat", "-x,", "-e", "instructions:u,cycles:u", "-o", stat] + cmd
        rc, cpu, mb, wall = e1build.timed(cmd, cwd, env, log, limit)
        r = {"exit": rc, "cpu_s": cpu, "peak_mb": mb, "wall_s": wall}
        if perf and not rc:
            for line in open(stat):
                f = line.split(",")
                if len(f) > 2 and f[2] in ("instructions:u", "cycles:u"): r[f[2]] = int(f[0])
        results[name] = r
        print(name, json.dumps(r), flush=True)
        if rc:
            print(open(log, errors="replace").read()[-4000:]); raise SystemExit(1)

    def fresh(name):
        d = os.path.join(work, name); shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
        project = kernels.project(os.path.join(d, "project"), [os.path.join(s1, "translated"), os.path.join(s1, "lib")])
        env = dict(os.environ, FIRMIANA_SELFHOST="1", ELM_HOME=kernels.home(d))
        env.pop("FIRMIANA_HOME", None)
        return project, env

    def gcc(name, d):
        cmd = (["gcc", "-O1", "-w", "-ffp-contract=off", "firmiana-e1.c"] + kernels.sources() + [os.path.join(s1, "t5_assets.c")]
               + ["-I" + os.path.join(ROOT, "runtime"), "-o", "firmiana-e1", "-lm", "-lpthread", "-lz", "-lcurl"])
        step(name, cmd, d, dict(os.environ))

    off, env = fresh("off")
    step("off_c", [compiler, "make", "src/Terminal/SelfMain.fmn", "--output=firmiana-e1.c"], off, dict(env, **{a.off: "1"}))
    gcc("off_gcc", off)
    on = os.path.join(s1, "project")
    exes = {"off": os.path.join(off, "firmiana-e1"), "on": os.path.join(on, "firmiana-e1")}
    for n in (1, 2, 3):
        for side in ("off", "on"):
            project, env = fresh("run")
            step("%s_run%d" % (side, n), [exes[side], "make", "src/Terminal/SelfMain.fmn", "--output=firmiana-e1.c"], project, env, perf=True)
    for side, d in (("off", off), ("on", on)):
        c = os.path.join(d, "firmiana-e1.c")
        text = open(c, errors="replace").read()
        results[side] = {"c_bytes": os.path.getsize(c), "c_lines": text.count("\n"), "tested_calls": text.count("->rsig == "),
                         "exe_bytes": os.path.getsize(exes[side])}
        print(side, json.dumps(results[side]), flush=True)
    json.dump(results, open(os.path.join(work, "e1.json"), "w"), indent=1)
    return 0


if __name__ == "__main__":
    sys.exit(main())
