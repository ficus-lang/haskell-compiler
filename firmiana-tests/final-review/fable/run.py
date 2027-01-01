#!/usr/bin/env python3
"""REV-6 (docs/notes/FINAL-REVIEW-2.md): the programs of the second reading, one compile or run at a time.

  python3 firmiana-tests/final-review/fable/run.py --elm B --elm-ref bin/elm0193 --elm-home H [--only Out,Str] [--builds asan,gcc,tsan] [--keep DIR]

Out, Str: as ../run.py does its programs (strict checks, the output of the C of --no-rc, 0 objects live; Str with 0, 1, 2, 8 and 16 workers, also under
TSan), then ../twincaps.py on the C. Run it inside one memory-limited scope. stop.py (the end of the process beside workers) and tysan.sh (wide
objects under TypeSanitizer) are run on their own. Last line: `fable: N ok, M failures`."""
import argparse, glob, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, os.path.dirname(HERE))
import run as base


def main():
    ap = argparse.ArgumentParser()
    for x in ("--elm", "--elm-ref", "--elm-home"): ap.add_argument(x, required=True)
    for x in ("--only", "--builds", "--keep"): ap.add_argument(x)
    a = ap.parse_args(); a.elm = os.path.abspath(a.elm); a.elm_ref = os.path.abspath(a.elm_ref); a.wasm = False
    env = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}; env.update(ELM_HOME=os.path.abspath(a.elm_home), FMN_STRICT_CHECKS="1", ASAN_OPTIONS="detect_leaks=1")
    if a.keep: os.makedirs(a.keep, exist_ok=True)
    tmp = tempfile.mkdtemp(prefix="fable-", dir=a.keep or os.environ.get("TMPDIR")); ok = bad = 0
    for f in sorted(glob.glob(HERE + "/*.fmn")):
        m = os.path.basename(f)[:-4]
        if a.only and m not in a.only.split(",") or m.startswith("Stop"): continue
        for good, msg in base.program(a, env, tmp, f):
            ok += good; bad += not good
            if not good: print("FAIL " + msg.replace("\n", " | "), flush=True)
        c = os.path.join(tmp, m, "on.c")
        if os.path.exists(c):
            p = subprocess.run([sys.executable, os.path.join(os.path.dirname(HERE), "twincaps.py"), c], capture_output=True, text=True); print(m + ": " + p.stdout.strip(), flush=True)
            ok += p.returncode == 0; bad += p.returncode != 0
    if not a.keep: shutil.rmtree(tmp, ignore_errors=True)
    print("fable: %d ok, %d failures" % (ok, bad)); return 1 if bad else 0


if __name__ == "__main__": sys.exit(main())
