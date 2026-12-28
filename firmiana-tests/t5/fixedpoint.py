#!/usr/bin/env python3
"""fixedpoint.py --compiler FIRMIANA [--t5 EXE] [--hie DIR] [--work DIR] [--level LEVEL] [--from STAGE] [--to STAGE] [--no-smoke]
T5-FP: the fixed point of the self-hosted compiler.

  stage 1  the translation of this tree (t5), C1 made by FIRMIANA (the Haskell compiler of the same tree), N1 = gcc C1
  stage 2  C2 made by N1 from the same translated sources, N2 = gcc C2
  stage 3  C3 made by N2 from the same translated sources
  smoke    N2 against N1 on the programs of runall/suite.json and on the runner of test1; `run`, `test`, manifests, `install`, `diff`, `bump`, `gui`, git packages, `repl` and `reactor` against FIRMIANA (e1smoke.py)
gcc compiles C1 and C2 in several files, which the stage's compiler writes beside the one file at -O2
(e1build.py; E1_ONE_FILE=1: one file, -O1).
The fixed point holds when C1 = C2 = C3, byte for byte (nothing is cut or ignored). Each make starts from a fresh project and a
fresh package home, so no stage reads what another wrote. Every step runs as e1build.py's (systemd-run, MemoryMax=10G, no swap,
timeout, /usr/bin/time); hashes, CPU time, peak memory and elapsed time are printed and written to WORK/fixedpoint.json.
--from 2 or 3 reuses what WORK already has of the earlier stages. Exit code 0: the fixed point holds and the smoke test passes.
Before it runs: FIRMIANA built from this tree, the HIE files of this tree and the translator (firmiana-tools/t5/README.md, steps 1
and 2); t5 refuses HIE files of other sources."""
import argparse, filecmp, hashlib, json, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
TOOL = os.path.join(ROOT, "firmiana-tools", "t5")
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(TOOL, "check"))
import e1build, kernels


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""): h.update(block)
    return h.hexdigest()


def first_difference(a, b):
    """(line number, the two lines) of the first line that differs"""
    with open(a, "rb") as fa, open(b, "rb") as fb:
        n = 0
        while True:
            x, y = fa.readline(), fb.readline(); n += 1
            if x != y: return n, x[:300], y[:300]
            if not x: return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True)
    ap.add_argument("--t5")
    ap.add_argument("--hie", default=os.path.join(ROOT, "dist-newstyle", "t5-hie"))
    ap.add_argument("--work", default=os.path.join(os.environ.get("TMPDIR", "/tmp"), "t5-fixedpoint"))
    ap.add_argument("--level", help="default: e1build.py's, -O2 in parts, -O1 as one file")
    ap.add_argument("--from", dest="start", type=int, default=1, choices=[1, 2, 3])
    ap.add_argument("--to", dest="end", type=int, default=3, choices=[1, 2, 3])
    ap.add_argument("--no-smoke", action="store_true")
    a = ap.parse_args(); a.level = e1build.level_of(a.level)
    work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True)
    report = os.path.join(work, "fixedpoint.json")
    results = json.load(open(report)) if os.path.exists(report) and a.start > 1 else {}
    s1 = os.path.join(work, "stage1")

    def save():
        json.dump(results, open(report, "w"), indent=1)

    def say(name, r):
        print("%-14s CPU %8.1f s  peak %6d MB  elapsed %8.1f s" % (name, r["cpu_s"], r["peak_mb"], r["wall_s"]), flush=True)

    def step(name, cmd, cwd, env, limit):
        log = os.path.join(work, name + ".log")
        rc, cpu, mb, wall = e1build.timed(cmd, cwd, env, log, limit)
        results[name] = {"exit": rc, "cpu_s": cpu, "peak_mb": mb, "wall_s": wall}; save()
        say(name, results[name])
        if rc:
            print("%s: exit %d\n%s" % (name, rc, open(log, errors="replace").read()[-6000:])); sys.exit(1)

    def stage_c(n, text=True):
        path = os.path.join(work, "stage%d" % n, "project", "firmiana-e1.c")
        results["stage%d_c" % n] = {"sha256": sha(path), "bytes": os.path.getsize(path)}; save()
        print("stage %d C: %d bytes, sha256 %s" % (n, os.path.getsize(path), results["stage%d_c" % n]["sha256"]), flush=True)
        return path

    def exe(n):
        return os.path.join(work, "stage%d" % n, "project", "firmiana-e1")

    def native_make(n, by):
        """stage n's C: the compiler `by` on a fresh copy of the sources of stage 1 with a fresh package home"""
        d = os.path.join(work, "stage%d" % n)
        shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
        project = kernels.project(os.path.join(d, "project"), [os.path.join(s1, "translated"), os.path.join(s1, "lib")])
        env = dict(os.environ, FIRMIANA_SELFHOST="1", ELM_HOME=kernels.home(d), FIRMIANA_SPLIT_C="0" if e1build.ONE_FILE else "1")
        env.pop("FIRMIANA_HOME", None)
        step("stage%d_make" % n, [by, "make", "src/Terminal/SelfMain.fmn", "--output=firmiana-e1.c"], project, env, 7200)

    def gcc(n):
        d = os.path.join(work, "stage%d" % n, "project")
        cmd = e1build.compile_command(d, a.level, [], os.path.join(s1, "t5_assets.c"))     # WIN-D4b3: stage 1's (e1build.py)
        print("build: " + e1build.built_as(d, a.level), flush=True)
        step("stage%d_gcc" % n, cmd, d, dict(os.environ), 7200)

    if a.start <= 1:
        cmd = [sys.executable, os.path.join(HERE, "e1build.py"), "--compiler", a.compiler, "--hie", a.hie, "--work", s1,
               "--level=" + a.level]
        if a.t5: cmd += ["--t5", a.t5]
        if subprocess.run(cmd).returncode: return 1
        for name, r in json.load(open(os.path.join(s1, "e1build.json"))).items():
            if "cpu_s" in r: results["stage1_" + {"c": "make"}.get(name, name)] = r
        save()
    c = {1: stage_c(1)}
    for n in (2, 3):
        if not a.start <= n <= a.end:
            if n <= a.end:
                c[n] = stage_c(n)
            continue
        native_make(n, exe(n - 1))
        c[n] = stage_c(n)
        if n == 2: gcc(2)

    bad = 0
    for n in sorted(c)[1:]:
        if filecmp.cmp(c[n - 1], c[n], shallow=False):
            print("ok   stage %d C = stage %d C" % (n, n - 1))
        else:
            bad += 1
            line, x, y = first_difference(c[n - 1], c[n])
            print("FAIL stage %d C differs from stage %d C, first at line %d:\n  %r\n  %r" % (n, n - 1, line, x, y))

    if a.end >= 2 and not a.no_smoke:
        rc = subprocess.run([sys.executable, os.path.join(HERE, "e1smoke.py"), "--new", exe(2), "--ref", exe(1), "--gen", os.path.abspath(a.compiler),
                             "--work", os.path.join(work, "smoke"), "--only", "suite,test1,run,manifest,commands,gitpkg,repl,reactor"]).returncode
        results["smoke_exit"] = rc; save()
        bad += rc != 0

    for n in sorted(c): print("stage %d: %s" % (n, results["stage%d_c" % n]["sha256"]))
    print("fixedpoint: %s" % ("holds" if not bad and a.end == 3 else "%d failed" % bad if bad else "stages up to %d equal" % a.end))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
