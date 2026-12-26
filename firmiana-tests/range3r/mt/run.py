#!/usr/bin/env python3
"""mt/run.py -- RANGE-3 review: fast loops on worker threads. BIN must be a compiler with RANGE-3 and T1c-3 or later (a merge).
Guard on and off, FMN_WORKERS 0, 1 and 4: the same output; gcc -O2 (20 runs each), ASan + UBSan + FMN_CHECK, ThreadSanitizer.
  python3 firmiana-tests/range3r/mt/run.py --elm BIN --elm-home DIR"""
import argparse, os, re, shutil, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, os.path.join(HERE, "..")); import run as R  # noqa: E402
FLAV = {"O2": ["-O2"], "asan": ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL", "-DFMN_CHECK", "-DFMN_STATS"], "tsan": ["-O1", "-g", "-fsanitize=thread"]}
ap = argparse.ArgumentParser(); ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); a = ap.parse_args()
work = tempfile.mkdtemp(prefix="range3r-mt-"); want = None; bad = runs = 0
for tag, env in (("off", {"FIRMIANA_NO_RANGEGUARD": "1"}), ("on", {})):
    d = os.path.join(work, tag); shutil.copytree(HERE, d)
    e = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}; e.update(env, ELM_HOME=os.path.abspath(a.elm_home))
    p = subprocess.run(R.cap(300) + [os.path.abspath(a.elm), "make", "src/Main.fmn", "--output=main.c", "--rc"], cwd=d, env=e, capture_output=True, text=True)
    if p.returncode: print((p.stdout + p.stderr)[-2000:]); sys.exit(1)
    c = open(os.path.join(d, "main.c")).read()
    print("%s: %d fast loops, MT %s" % (tag, c.count("/* range guard: "), bool(re.search(r"define FMN_MT\b", c))))
    for f, flags in FLAV.items():
        q = subprocess.run(R.cap(600) + ["gcc", "-std=c99", "-ffp-contract=off", "-w"] + flags + ["main.c", "-o", f, "-lm", "-lpthread"], cwd=d, capture_output=True, text=True)
        if q.returncode: print(tag, f, q.stderr[-1500:]); bad += 1; continue
        for n in ("0", "1", "4"):
            for _ in range(20 if f == "O2" else 3):
                r = subprocess.run(R.cap(300) + ["./" + f], cwd=d, capture_output=True, text=True, env=dict(os.environ, FMN_WORKERS=n, ASAN_OPTIONS="detect_leaks=0")); runs += 1
                want = want or r.stdout
                if r.returncode or r.stdout != want or len(want) < 200 or "WARNING: ThreadSanitizer" in r.stderr:
                    bad += 1; print("FAIL %s %s workers %s: exit %d %s %s" % (tag, f, n, r.returncode, r.stdout[:300], r.stderr[-800:])); break
print("range3r-mt: %d runs, %d failed" % (runs, bad)); shutil.rmtree(work); sys.exit(1 if bad else 0)
