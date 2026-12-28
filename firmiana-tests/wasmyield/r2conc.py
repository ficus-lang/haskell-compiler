#!/usr/bin/env python3
"""R2 #1: Concurrent's O9 under WASM-yield. A channel message sent in the turn that subscribes is kept while the Concurrent manager's
effects dispatch is under way (O9, runtime/fmn_conc.h fmn_conc_fx_pending). WASM-yield defers the dispatch's FX mails
(fmn_wasm_yield_defer), so before the fix the check saw no dispatch and dropped the message: with FMN_WASM_YIELD_STEPS=1
T1aChanDrop lost `FromChan 1` and everything after it.

The O9 programs of firmiana-tests/t1a are built as reactors (make --output=P.mjs) and driven by wasmports/run_wasm.mjs with the default
budget and with FMN_WASM_YIELD_STEPS=1 (one step per call); stdout must equal t1a/expected (the output native C and JS both give).
  r2conc.py --elm BIN [--elm-home DIR]                     prints `wasmyield-r2: N cases, F failed`; exit 1 on any failure
Needs WASI_SDK_PATH and node; every node run is capped (systemd-run, MemoryMax=4G)."""
import argparse, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
FT = os.path.dirname(HERE)
WS = os.path.dirname(os.path.dirname(FT))
DRIVER = os.path.join(FT, "wasmports", "run_wasm.mjs")
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "--quiet", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]
PROGRAMS = ["T1aChanDrop", "T1aChannel"]
BUDGETS = {"default": {}, "steps1": {"FMN_WASM_YIELD_STEPS": "1"}}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", default=os.path.join(WS, "elm-home-difftest", "0.19.3"))
    a = ap.parse_args()
    if not os.environ.get("WASI_SDK_PATH"):
        print("wasmyield-r2: SKIP (WASI_SDK_PATH is not set)"); return 0
    tmp = tempfile.mkdtemp(dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    home = os.path.join(tmp, "home", os.path.basename(a.elm_home.rstrip("/")))
    shutil.copytree(a.elm_home, home)
    proj = os.path.join(tmp, "t1a")
    shutil.copytree(os.path.join(FT, "t1a"), proj, ignore=shutil.ignore_patterns("elm-stuff"))
    env = dict(os.environ, ELM_HOME=home)
    n = bad = 0
    for prog in PROGRAMS:
        mjs = os.path.join(tmp, "out", prog + ".mjs")
        p = subprocess.run([os.path.abspath(a.elm), "make", "src/%s.fmn" % prog, "--output=" + mjs], cwd=proj, env=env,
                           capture_output=True, timeout=600)
        want = open(os.path.join(FT, "t1a", "expected", prog + ".out")).read()
        for budget, extra in BUDGETS.items():
            n += 1
            what = "%s@%s" % (prog, budget)
            if p.returncode != 0:
                bad += 1; print("FAIL %s: make failed\n%s" % (what, (p.stdout + p.stderr).decode()[-600:])); continue
            r = subprocess.run(CAP + ["node", DRIVER, mjs], env=dict(os.environ, **extra), capture_output=True, timeout=300)
            out, err = r.stdout.decode(), r.stderr.decode()
            if r.returncode != 0 or out != want:
                bad += 1
                print("FAIL %s: exit %d\n--- got\n%s--- want\n%s%s" % (what, r.returncode, out[-800:], want[-800:], err[-400:]))
            else:
                print("ok   " + what)
    shutil.rmtree(tmp, ignore_errors=True)
    print("wasmyield-r2: %d cases, %d failed" % (n, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
