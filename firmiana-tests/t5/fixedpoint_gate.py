#!/usr/bin/env python3
"""fixedpoint_gate.py --compiler FIRMIANA --work DIR [--hie DIR] [--t5 EXE] [--fixedpoint SCRIPT] [--limit SECONDS]
GATES-R4c: the gate step `fixedpoint`: stages 1 to 3 of firmiana-tests/t5/fixedpoint.py byte for byte equal (T5-FP: about 20 minutes,
6.4 GB at most; an exclusive heavy step).

It builds what fixedpoint.py needs from the tree that is checked out (unless --hie and --t5 are given): the HIE files (the
compiler with +persistent-types +sequential, -O0, in a build directory of its own under WORK, so the normal build is not touched)
and t5 (firmiana-tools/t5, built where run.py builds it). Then it runs fixedpoint.py and judges what it printed. Every program runs
as systemd-run --user --scope -p MemoryMax=10G -p MemorySwapMax=0 -- timeout N.

The last line is `fixedpoint: holds, 3 stages equal` or `FAIL fixedpoint: REASON`; the three hashes are printed before it. It
fails (exit 1) when
  - a stage's C differs from the one before (fixedpoint.py says FAIL stage N), or the hashes printed are not all equal;
  - the run stops in a step (a Haskell module that t5 cannot translate leaves out what needs it, and `make` of stage 1 stops;
    the step, its exit code and, from t5-report.txt, the lines that name what was not translated, are printed);
  - fewer than three stage hashes were printed, the smoke test failed, or fixedpoint.py exited non-zero for another reason."""
import argparse, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--"]


def judge(rc, text, report=""):
    """(reasons that fail the step, the hashes found); `text` is what fixedpoint.py printed, `report` the t5 report's text"""
    why = []
    hashes = dict((int(n), h) for n, h in re.findall(r"^stage (\d): ([0-9a-f]{64})\s*$", text, re.M))
    for m in re.finditer(r"^FAIL stage (\d) C differs from stage (\d) C, first at line (\d+)", text, re.M):
        why.append("stage %s C differs from stage %s C (first at line %s)" % m.groups())
    # the exit codes of the steps count only when fixedpoint.py itself failed: t5 translate always exits 2 (what it leaves out on
    # purpose: repl, reactor ..., firmiana-tests/t5/e1build.py), and a passing run prints that line too
    if rc:
        stopped = [(a or c, b or d) for a, b, c, d in re.findall(r"^(?:(\w+)\s+exit (\d+)\s+CPU|(\w+): exit (\d+)$)", text, re.M)]
        bad = [(s, e) for s, e in stopped if int(e) and not (s == "translate" and e == "2")]
        left = [l.strip() for l in report.split("\n") if re.search(r"UNMAPPED|PENDING", l)][:5]
        for s, e in bad: why.append("the run stopped in step %s (exit %s)" % (s, e))
        if bad and left: why.append("a possible cause, from t5-report.txt (t5 left out): " + " | ".join(x[:120] for x in left))
    if sorted(hashes) != [1, 2, 3]: why.append("%d of 3 stage hashes printed" % len(hashes))
    elif len(set(hashes.values())) != 1 and not any("differs" in w for w in why): why.append("the stage hashes are not all equal")
    if re.search(r"^FAIL .*smoke|smoke.*\bFAIL\b", text, re.M | re.I): why.append("the smoke test failed")
    if rc and not why: why.append("fixedpoint.py exited with %d" % rc)
    if not rc and "fixedpoint: holds" not in text: why.append("fixedpoint.py did not say that the fixed point holds")
    return why, hashes


def run(cmd, cwd, limit, log=None):
    """the output of the command under the memory cap and a time limit (exit code, text)"""
    p = subprocess.run(CAP + ["timeout", str(limit)] + cmd, cwd=cwd, capture_output=True, text=True, errors="replace")
    return p.returncode, p.stdout + p.stderr


def build(a, work):
    """(hie dir, t5 exe) from this tree: None for a build that failed (the reason is printed)"""
    hie, t5 = a.hie, a.t5
    if not hie:
        hie = os.path.join(work, "hie")
        subprocess.run(["sh", "firmiana-tests/stamp.sh"], cwd=ROOT, stderr=subprocess.DEVNULL)
        rc, out = run(["cabal", "-j1", "--offline", "--builddir=" + os.path.join(work, "hie-dist"), "build", "exe:fmn",
                       "--flags=+persistent-types +sequential",
                       "--ghc-options=-O0 -fwrite-ide-info -hiedir=%s +RTS -M6g -RTS" % hie], ROOT, 3000)
        if rc: print(out[-3000:]); print("FAIL fixedpoint: the HIE build failed (exit %d)" % rc); return None, None
    if not t5:
        tool = os.path.join(ROOT, "firmiana-tools", "t5")
        rc, out = run(["cabal", "build", "-j1", "--offline", "exe:t5", "--ghc-options=+RTS -M6g -RTS"], tool, 3000)
        if rc: print(out[-3000:]); print("FAIL fixedpoint: building t5 failed (exit %d)" % rc); return None, None
        rc, t5 = run(["cabal", "list-bin", "--offline", "exe:t5"], tool, 300)
        t5 = t5.strip().split("\n")[-1]
    return hie, t5


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True); ap.add_argument("--work", required=True)
    ap.add_argument("--hie"); ap.add_argument("--t5")
    ap.add_argument("--fixedpoint", default=os.path.join(HERE, "fixedpoint.py"))
    ap.add_argument("--limit", type=int, default=6000)
    a = ap.parse_args()
    work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True)
    hie, t5 = build(a, work)
    if not hie: return 1
    rc, text = run([sys.executable, a.fixedpoint, "--compiler", os.path.abspath(a.compiler), "--t5", t5, "--hie", hie,
                    "--work", os.path.join(work, "fp")], ROOT, a.limit)
    print(text[-12000:] if len(text) > 12000 else text, end="" if text.endswith("\n") else "\n")
    if rc == 124: text += "\nfixedpoint: timeout\n"
    report = ""
    try: report = open(os.path.join(work, "fp", "stage1", "translated", "t5-report.txt"), errors="replace").read()
    except OSError: pass
    why, hashes = judge(rc, text, report if rc else "")
    for n in sorted(hashes): print("stage %d: %s" % (n, hashes[n]))
    if why:
        for w in why: print("FAIL fixedpoint: " + w)
        return 1
    print("fixedpoint: holds, %d stages equal" % len(hashes))
    return 0


if __name__ == "__main__":
    sys.exit(main())
