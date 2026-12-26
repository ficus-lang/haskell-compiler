#!/usr/bin/env python3
"""winself.py --compiler FIRMIANA --work DIR [--stage1 DIR] [--full]
WIN-D2: the gate step `winself`: fmn.exe, the self-hosted compiler for Windows, is built from this tree and run under Wine
(docs/notes/WIN-D.md): winbuild.py, then winsmoke.py in its short form (--full: all of it, and
fmn.exe with -O1 as it is shipped, about 15 minutes; by hand after a change to the Windows layer, Win64.hs or WinHost.hs).

The translated sources are those of stage 1 of the step fixedpoint when it ran before in the same run (STAGE1: its
fixedpoint/fp/stage1); otherwise they are made here: the HIE files, t5 and the translation, about 6 minutes more. Every program
runs as e1build.py's (systemd-run, MemoryMax=10G, no swap, timeout).

The last line is `winself: N checks, M failed`, or `winself: SKIP (...)` without Wine or llvm-mingw; a check that fails, or a build
step, prints FAIL."""
import argparse, os, re, shutil, subprocess, sys, types

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import e1build
import fixedpoint_gate


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True); ap.add_argument("--work", required=True); ap.add_argument("--stage1"); ap.add_argument("--full", action="store_true")
    a = ap.parse_args()
    mingw = os.path.join(os.environ.get("FIRMIANA_MINGW") or os.path.join(os.path.dirname(e1build.ROOT), "tools", "llvm-mingw-20261202"), "bin", "x86_64-w64-mingw32-clang")
    if not os.path.isfile(mingw): print("winself: SKIP (no llvm-mingw at %s)" % mingw); return 0
    if not shutil.which("wine"): print("winself: SKIP (wine is not installed)"); return 0
    work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True); compiler = os.path.abspath(a.compiler)

    def step(name, script, *args):
        p = subprocess.run([sys.executable, os.path.join(HERE, script)] + list(args), capture_output=True, text=True, errors="replace")
        print(p.stdout + p.stderr, end="", flush=True)
        if p.returncode and script != "winsmoke.py": print("FAIL winself: %s (exit %d)" % (name, p.returncode)); sys.exit(1)
        return p.stdout

    stage1 = a.stage1 and os.path.abspath(a.stage1)
    if not (stage1 and os.path.isfile(os.path.join(stage1, "project", "src", "Terminal", "SelfMain.fmn")) and os.path.isfile(os.path.join(stage1, "project", "firmiana-e1"))):
        hie, t5 = fixedpoint_gate.build(types.SimpleNamespace(hie=None, t5=None), work)
        if not hie: print("FAIL winself: the HIE files or t5 were not built"); return 1
        stage1 = os.path.join(work, "stage1")
        step("the translation", "e1build.py", "--compiler", compiler, "--t5", t5, "--hie", hie, "--work", stage1, "--to", "translate")
    step("the build of fmn.exe", "winbuild.py", "--compiler", compiler, "--work", stage1, "--mingw", mingw, "--level=" + ("-O1" if a.full else "-O0"))
    out = step("the smoke test", "winsmoke.py", "--exe", os.path.join(stage1, "windows", "fmn.exe"), "--ref", compiler, "--mingw", mingw,
               "--work", os.path.join(work, "smoke"), *([] if a.full else ["--short"]))
    m = re.search(r"^winsmoke: (\d+) checks, (\d+) failed$", out, re.M)
    if not m: print("FAIL winself: the smoke test stopped"); return 1
    print("winself: %s checks, %s failed" % m.groups())
    return 1 if m.group(2) != "0" else 0


if __name__ == "__main__":
    sys.exit(main())
