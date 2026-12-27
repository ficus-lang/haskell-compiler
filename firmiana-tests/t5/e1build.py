#!/usr/bin/env python3
"""e1build.py --compiler FIRMIANA [--t5 EXE] [--hie DIR] [--work DIR] [--level -O1] [--from STEP] [--to STEP] [--cc-extra ARGS]
T5-E1: the whole compiler, translated, as a native executable (make, init, run and test: terminal/src/SelfMain.hs).

Steps (--from skips the earlier ones; their files must be in WORK):
  translate  t5 translate --subset all, with lib/ and kernel/ (as pilots.firmiana)
  c          FIRMIANA make src/Terminal/SelfMain.fmn --output=firmiana-e1.c (FIRMIANA_SELFHOST=1, an ELM_HOME with elm/bytes)
  gcc        gcc LEVEL -ffp-contract=off -fno-math-errno firmiana-e1.c kernel/*.c WORK/t5_assets.c -lm -lpthread -lz -lcurl -> WORK/project/firmiana-e1
             (WIN-D4b3: t5_assets.c, the files of reactor's pages, by firmiana-tools/t5/assets.py with FIRMIANA in the step c, or here if missing)
Every step runs under systemd-run (MemoryMax=10G, no swap) and /usr/bin/time: CPU, peak memory and elapsed time are printed
and written to WORK/e1build.json."""
import argparse, glob, json, os, shutil, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
TOOL = os.path.join(ROOT, "firmiana-tools", "t5")
sys.path.insert(0, os.path.join(TOOL, "check"))
import kernels
sys.path.insert(0, TOOL)
import assets
sys.path.insert(0, HERE)
import buildstamp

STEPS = ["translate", "c", "gcc"]


def timed(cmd, cwd, env, log, limit):
    """(exit code, CPU s, peak MB, elapsed s), the output in `log`"""
    with open(log, "w") as f:
        p = subprocess.run(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--",
                            "/usr/bin/time", "-f", "%U %S %M %e", "-o", log + ".time", "timeout", str(limit)] + cmd,
                           cwd=cwd, env=env, stdout=f, stderr=subprocess.STDOUT)
    t = open(log + ".time").read().strip().split("\n")[-1].split()
    if len(t) < 4: return p.returncode, 0.0, 0, 0.0
    return p.returncode, round(float(t[0]) + float(t[1]), 1), int(t[2]) // 1024, float(t[3])


def merge(src, dst):
    shutil.copytree(src, dst, dirs_exist_ok=True, ignore=shutil.ignore_patterns("*.c", "t5-report.txt"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True)
    ap.add_argument("--t5")
    ap.add_argument("--hie", default=os.path.join(ROOT, "dist-newstyle", "t5-hie"))
    ap.add_argument("--work", default=os.path.join(os.environ.get("TMPDIR", "/tmp"), "t5-e1"))
    ap.add_argument("--level", default="-O1")
    ap.add_argument("--cc-extra", default="")
    ap.add_argument("--from", dest="start", default="translate", choices=STEPS)
    ap.add_argument("--to", dest="end", default="gcc", choices=STEPS)
    a = ap.parse_args()
    compiler = os.path.abspath(a.compiler)
    t5 = a.t5 or subprocess.run(["cabal", "list-bin", "-v0", "exe:t5"], cwd=TOOL, capture_output=True, text=True).stdout.strip()
    work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True)
    out, lib, d = os.path.join(work, "translated"), os.path.join(work, "lib"), os.path.join(work, "project")
    report = os.path.join(work, "e1build.json")
    results = json.load(open(report)) if os.path.exists(report) and a.start != "translate" else {}
    run = STEPS[STEPS.index(a.start):STEPS.index(a.end) + 1]

    def step(name, cmd, cwd, env, limit, ok=(0,)):
        rc, cpu, mb, wall = timed(cmd, cwd, env, os.path.join(work, name + ".log"), limit)
        results[name] = {"exit": rc, "cpu_s": cpu, "peak_mb": mb, "wall_s": wall}
        json.dump(results, open(report, "w"), indent=1)
        print("%-10s exit %d  CPU %.1f s  peak %d MB  elapsed %.1f s" % (name, rc, cpu, mb, wall), flush=True)
        if rc not in ok:
            print(open(os.path.join(work, name + ".log"), errors="replace").read()[-6000:]); sys.exit(1)

    env = dict(os.environ, FIRMIANA_SELFHOST="1")
    env.pop("FIRMIANA_HOME", None)
    # T5-E2: the C step runs with +RTS -xn -A16m -M8g (non-moving old generation, no copy of the live heap: 7.6 GB; -M6g is a heap overflow)
    # REUSE-2 2a: -M9g (the step peaked at 7,871 MB with PT-1, of 8 GB)
    # T5-E2: t5 embeds the values of the build (Firmiana.BuildInfo) from these two variables, as TH reads them; unset they were "unknown"
    def git(*args):
        return subprocess.run(["git"] + list(args), cwd=ROOT, capture_output=True, text=True).stdout.strip()
    commit = git("rev-parse", "--short=8", "HEAD")
    if commit and git("status", "--porcelain", "--untracked-files=no", "--", ".", ":!compiler/src/Firmiana/BuildInfo.hs"): commit += "+dirty"
    # GATE-FIX 1: the stamp of the compiler under test (buildstamp.py), git only for a compiler that prints none
    stamp = buildstamp.of_compiler(os.path.abspath(a.compiler))
    if stamp: commit, date = stamp
    else: date = git("log", "-1", "--format=%cs")
    env.setdefault("FIRMIANA_BUILD_COMMIT", commit or "unknown")
    env.setdefault("FIRMIANA_BUILD_DATE", date or "unknown")
    if "translate" in run:
        for x in (out, lib): shutil.rmtree(x, ignore_errors=True)
        for s in (os.path.join(TOOL, "lib"), kernels.KERNEL): merge(s, lib)
        # exit 2: other commands (repl, reactor, ...) have UNMAPPED declarations, left out with what needs them
        step("translate", [t5, "translate", "--hie", a.hie, "--out", out, "--lib", lib, "--names", os.path.join(TOOL, "t5-names.tsv"),
                           "--expect", os.path.join(TOOL, "expect"),
                           "--subset", "all", "+RTS", "-M6g", "-RTS"], ROOT, env, 3000, ok=(0, 2))
        kernels.project(d, [out, lib])
    if "c" in run:
        env["ELM_HOME"] = os.path.join(work, "home-bytes") if os.path.isdir(os.path.join(work, "home-bytes")) else kernels.home(work)
        step("c", [compiler, "make", "src/Terminal/SelfMain.fmn", "--output=firmiana-e1.c", "+RTS", "-xn", "-A16m", "-M9g", "-RTS"], d, env, 7200)
        c = os.path.join(d, "firmiana-e1.c")
        size = os.path.getsize(c); lines = sum(1 for _ in open(c, "rb"))
        results["c_file"] = {"bytes": size, "lines": lines}
        json.dump(results, open(report, "w"), indent=1)
        print("C: %d bytes, %d lines" % (size, lines))
        assets.make(compiler, os.path.join(work, "t5_assets.c"), os.path.join(work, "assets"))
    if "gcc" in run:
        if not os.path.exists(os.path.join(work, "t5_assets.c")): assets.make(compiler, os.path.join(work, "t5_assets.c"), os.path.join(work, "assets"))
        cmd = (["gcc", a.level, "-w", "-ffp-contract=off", "-fno-math-errno"] + a.cc_extra.split() + ["firmiana-e1.c"] + kernels.sources() + [os.path.join(work, "t5_assets.c")]
               + ["-I" + os.path.join(ROOT, "runtime"), "-o", "firmiana-e1", "-lm", "-lpthread", "-lz", "-lcurl"])
        step("gcc", cmd, d, env, 7200)
        print("executable: %s (%d bytes)" % (os.path.join(d, "firmiana-e1"), os.path.getsize(os.path.join(d, "firmiana-e1"))))


if __name__ == "__main__":
    main()
