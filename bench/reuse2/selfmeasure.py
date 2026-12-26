#!/usr/bin/env python3
"""REUSE-2: the self-hosted compiler compiling itself, with each slice on and off.

    python3 bench/reuse2/selfmeasure.py --compiler BIN --stage1 DIR --hie DIR --t5 EXE --work DIR [--configs off,d,da,all]

DIR of --stage1 is `fp/stage1` of a finished run of firmiana-tests/t5/fixedpoint_gate.py (the translated sources of this tree);
--hie and --t5 are what that run built (`hie`, and `cabal list-bin exe:t5` in firmiana-tools/t5). For each configuration (the
switches of the compiler, as in measure.py):

  c      BIN (the Haskell compiler) makes the C of the translated compiler, as firmiana-tests/t5/e1build.py does: CPU, peak memory, bytes
  gcc    gcc -O1 of it: the self-hosted compiler of this configuration
  self   that compiler makes the same C from the same sources, in a fresh project with a fresh package home:
         instructions:u (perf stat), CPU, peak memory, and whether its C equals the C of step c

A heavy run (9 GB): only as `bash firmiana-tests/gatelock.sh run -x NAME python3 bench/reuse2/selfmeasure.py ...`."""
import argparse, hashlib, json, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
T5 = os.path.join(REPO, "firmiana-tests", "t5")
sys.path.insert(0, T5)
sys.path.insert(0, os.path.join(REPO, "firmiana-tools", "t5", "check"))
import kernels                                                            # project(), home(): as fixedpoint.py makes a stage

OFF = {"FIRMIANA_NO_VOLATILE_LOADS": "1", "FIRMIANA_NO_REUSE_TREES": "1", "FIRMIANA_BORROW_REUSE": "0"}
CONFIGS = {"off": OFF, "d": {"FIRMIANA_NO_REUSE_TREES": "1", "FIRMIANA_BORROW_REUSE": "0"}, "da": {"FIRMIANA_BORROW_REUSE": "0"}, "all": {}}


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""): h.update(block)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True); ap.add_argument("--stage1", required=True); ap.add_argument("--hie", required=True)
    ap.add_argument("--t5", required=True); ap.add_argument("--work", required=True); ap.add_argument("--configs", default="off,d,da,all")
    a = ap.parse_args()
    work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True)
    rows = {}
    for cfg in a.configs.split(","):
        w = os.path.join(work, cfg)
        if os.path.isdir(w): print("%s: %s exists already, not run again" % (cfg, w)); continue
        os.makedirs(w)
        for part in ("translated", "lib"): shutil.copytree(os.path.join(a.stage1, part), os.path.join(w, part))
        kernels.project(os.path.join(w, "project"), [os.path.join(w, "translated"), os.path.join(w, "lib")])
        env = dict(os.environ); [env.pop(k, None) for k in OFF]; env.update(CONFIGS[cfg])
        p = subprocess.run([sys.executable, os.path.join(T5, "e1build.py"), "--compiler", os.path.abspath(a.compiler), "--hie", a.hie, "--t5", a.t5,
                            "--work", w, "--from", "c", "--to", "gcc"], env=env, capture_output=True, text=True)
        print(p.stdout[-1500:], flush=True)
        if p.returncode: print("%s: e1build failed (exit %d) %s" % (cfg, p.returncode, p.stderr[-800:])); continue
        r = json.load(open(os.path.join(w, "e1build.json")))
        c1 = os.path.join(w, "project", "firmiana-e1.c")
        # the self-hosted compiler of this configuration on its own sources
        d = os.path.join(w, "self")
        os.makedirs(d)
        project = kernels.project(os.path.join(d, "project"), [os.path.join(w, "translated"), os.path.join(w, "lib")])
        senv = dict(env, FIRMIANA_SELFHOST="1", ELM_HOME=kernels.home(d)); senv.pop("FIRMIANA_HOME", None)
        log = os.path.join(d, "make.log")
        with open(log, "w") as f:
            q = subprocess.run(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--",
                                "perf", "stat", "-x", ";", "-e", "instructions:u,cycles:u", "-o", log + ".perf", "--",
                                "/usr/bin/time", "-f", "%U %S %M", "-o", log + ".time", "timeout", "7200",
                                os.path.join(w, "project", "firmiana-e1"), "make", "src/Terminal/SelfMain.fmn", "--output=firmiana-e1.c"],
                               cwd=project, env=senv, stdout=f, stderr=subprocess.STDOUT)
        vals = {}
        for line in open(log + ".perf"):
            parts = line.split(";")
            if len(parts) > 2 and parts[0].isdigit(): vals[parts[2].split(":")[0]] = int(parts[0])
        t = open(log + ".time").read().strip().split("\n")[-1].split()
        c2 = os.path.join(project, "firmiana-e1.c")
        same = os.path.isfile(c2) and sha(c2) == sha(c1)
        rows[cfg] = {"c_cpu_s": r["c"]["cpu_s"], "c_peak_mb": r["c"]["peak_mb"], "c_bytes": os.path.getsize(c1), "c_sha": sha(c1)[:16],
                     "self_exit": q.returncode, "self_instructions": vals.get("instructions", 0), "self_cycles": vals.get("cycles", 0),
                     "self_cpu_s": float(t[0]) + float(t[1]), "self_peak_mb": int(t[2]) // 1024, "self_c_equal": same}
        json.dump(rows, open(os.path.join(work, "selfmeasure.json"), "w"), indent=1)
        x = rows[cfg]
        print("%-4s C step: CPU %.0f s, peak %d MB, own C %d bytes (%s) | self-compile: exit %d, %.2f G instructions, %.2f G cycles, CPU %.0f s, peak %d MB, C %s"
              % (cfg, x["c_cpu_s"], x["c_peak_mb"], x["c_bytes"], x["c_sha"], x["self_exit"], x["self_instructions"] / 1e9, x["self_cycles"] / 1e9,
                 x["self_cpu_s"], x["self_peak_mb"], "equal to the C step's" if same else "DIFFERS from the C step's"), flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
