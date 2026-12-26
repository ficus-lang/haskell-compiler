#!/usr/bin/env python3
"""gatesr4c_test.py -- proofs of the GATES-R4c step `fixedpoint` without the 20 minutes: fixedpoint_gate.py on stand-ins for
fixedpoint.py (stages equal, stages differ, a step that stops because a module could not be translated, no hashes), the real
fixedpoint.py on stand-in compilers (--from 3: stage 3's C made by a script), and gateverdict.py on made-up step logs.
python3 firmiana-tests/gatesr4c_test.py [--real]"""
import os, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
R = os.path.dirname(HERE)
sys.path.insert(0, HERE); sys.path.insert(0, os.path.join(HERE, "t5"))
import fixedpoint_gate as fg           # noqa: E402
from gatesr4a_test import verdict      # noqa: E402

fails = 0
H = "ab" * 32
G = "cd" * 32


def check(label, got, want):
    global fails
    if got != want: fails += 1
    print("%-4s %-52s %s" % ("ok" if got == want else "FAIL", label, got))


# the lines of a passing run, in the formats of e1build.py and fixedpoint.py (nq/logs/gatesr4c-affected.log: translate exits 2 on purpose)
REAL = ("translate   exit 2  CPU 30.1 s  peak 2043 MB  elapsed 31.0 s\nc           exit 0  CPU 109.0 s  peak 6400 MB  elapsed 120.5 s\n"
        "C: 67926391 bytes, 1500000 lines\ngcc         exit 0  CPU 138.0 s  peak 6000 MB  elapsed 140.2 s\nexecutable: /x/stage1/project/firmiana-e1 (9000000 bytes)\n"
        "stage 1 C: 67926391 bytes, sha256 %(1)s\nstage2_make    CPU    174.0 s  peak   1300 MB  elapsed    180.0 s\nstage 2 C: 67926391 bytes, sha256 %(2)s\n"
        "stage2_gcc     CPU    139.0 s  peak   6000 MB  elapsed    141.0 s\nstage3_make    CPU    174.0 s  peak   1300 MB  elapsed    180.0 s\n"
        "stage 3 C: 67926391 bytes, sha256 %(3)s\n")
OKS = "ok   stage 2 C = stage 1 C\nok   stage 3 C = stage 2 C\n"
def hashes(a, b, c, n=3):
    return "".join("stage %d: %s\n" % (i + 1, h) for i, h in enumerate((a, b, c)[:n]))
EQUAL = REAL % {"1": H, "2": H, "3": H} + OKS + hashes(H, H, H) + "fixedpoint: holds\n"
DIFFER = (REAL % {"1": H, "2": H, "3": G} + "ok   stage 2 C = stage 1 C\nFAIL stage 3 C differs from stage 2 C, first at line 7:\n  b'a'\n  b'b'\n"
          + hashes(H, H, G) + "fixedpoint: 1 failed\n")
# a module that t5 cannot translate: translate exits 2 as always, and make of stage 1 stops
STOPPED = ("translate   exit 2  CPU 30.0 s  peak 2000 MB  elapsed 31.0 s\nc          exit 1  CPU 5.0 s  peak 900 MB  elapsed 6.0 s\n"
           "src/Foo/NewModule.fmn:3:1 -- UNKNOWN IMPORT\n")
STOP2 = "stage2_make: exit 1\nthe C of stage 2 could not be made\n"
MISSING = REAL % {"1": H, "2": H, "3": H} + OKS + hashes(H, H, H, 2) + "fixedpoint: stages up to 2 equal\n"
SMOKE = REAL % {"1": H, "2": H, "3": H} + OKS + "FAIL smoke: suite program fib differs\n" + hashes(H, H, H) + "fixedpoint: 1 failed\n"
TIMEOUT = REAL.split("stage2_make")[0] % {"1": H}


def stub(tmp, name, text, rc):
    p = os.path.join(tmp, name)
    open(p, "w").write("import sys\nsys.stdout.write(%r)\nsys.exit(%d)\n" % (text, rc))
    return p


def wrapper(tmp, name, text, rc, report=None):
    work = os.path.join(tmp, "w_" + name)
    if report is not None:
        d = os.path.join(work, "fp", "stage1", "translated"); os.makedirs(d); open(os.path.join(d, "t5-report.txt"), "w").write(report)
    p = subprocess.run([sys.executable, os.path.join(HERE, "t5", "fixedpoint_gate.py"), "--compiler", "/bin/true", "--work", work,
                        "--hie", "x", "--t5", "x", "--fixedpoint", stub(tmp, name + ".sh", text, rc)], capture_output=True, text=True)
    return p.returncode, p.stdout.strip().split("\n")[-1] if p.stdout.strip() else "", p.stdout


def real(tmp):
    """fixedpoint.py itself: stages 1 and 2 are made-up files, stage 3's C comes from a stand-in `firmiana-e1 make`"""
    for label, c3, want in (("same C", "same", 0), ("another C", "other", 1)):
        w = os.path.join(tmp, "real_" + label.split()[0] + c3)
        for n in (1, 2):
            d = os.path.join(w, "stage%d" % n, "project"); os.makedirs(d)
            open(os.path.join(d, "firmiana-e1.c"), "w").write("int main(void){return 0;}\n")
        os.makedirs(os.path.join(w, "stage1", "translated")); os.makedirs(os.path.join(w, "stage1", "lib"))
        exe = os.path.join(w, "stage2", "project", "firmiana-e1")
        open(exe, "w").write("#!/bin/sh\nif [ %s = same ]; then echo 'int main(void){return 0;}' > firmiana-e1.c; else echo 'int main(void){return 1;}' > firmiana-e1.c; fi\n" % c3)
        os.chmod(exe, 0o755)
        p = subprocess.run([sys.executable, os.path.join(HERE, "t5", "fixedpoint.py"), "--compiler", "/bin/true", "--work", w,
                            "--from", "3", "--no-smoke"], capture_output=True, text=True)
        print("     fixedpoint.py, stage 3 C %s:" % ("equal" if c3 == "same" else "different"), p.stdout.strip().split("\n")[-1][:90])
        check("fixedpoint.py itself, " + label, p.returncode, want)


def main():
    with tempfile.TemporaryDirectory(prefix="r4c.", dir=os.environ.get("TMPDIR")) as tmp:
        why, h = fg.judge(0, EQUAL); check("judge: stages equal", (why, len(h)), ([], 3))
        why, h = fg.judge(1, DIFFER); check("judge: stage 3 differs", any("stage 3 C differs from stage 2" in w for w in why), True)
        why, h = fg.judge(1, STOPPED, "x\nUNMAPPED Foo.bar\n")
        check("judge: translate/c stop", [any("step c (exit 1)" in w for w in why), any("possible cause" in w and "UNMAPPED Foo.bar" in w for w in why)], [True, True])
        why, h = fg.judge(1, STOP2); check("judge: stage 2 make stops", any("step stage2_make (exit 1)" in w for w in why), True)
        why, h = fg.judge(0, EQUAL.split("stage 1: ")[0] + "fixedpoint: holds\n"); check("judge: no hashes", any("0 of 3" in w for w in why), True)
        why, h = fg.judge(0, EQUAL.replace(H + "\nfixedpoint", G + "\nfixedpoint")); check("judge: hashes unequal, exit 0", bool(why), True)
        why, h = fg.judge(0, EQUAL, "UNMAPPED Foo.bar\n"); check("judge: passing run, translate exit 2, UNMAPPED lines", why, [])
        why, h = fg.judge(1, MISSING); check("judge: a stage missing", any("2 of 3" in w for w in why), True)
        why, h = fg.judge(1, SMOKE); check("judge: smoke test failed", any("smoke" in w for w in why), True)
        why, h = fg.judge(124, TIMEOUT); check("judge: timeout", bool(why) and any("0 of 3" in w or "1 of 3" in w for w in why), True)
        why, h = fg.judge(1, STOPPED, "UNMAPPED Foo.bar\n"); check("judge: translate's 2 is not named as the stop", any("step translate" in w for w in why), False)
        why, h = fg.judge(0, EQUAL.replace("fixedpoint: holds\n", "")); check("judge: no 'holds' line", bool(why), True)
        why, h = fg.judge(137, EQUAL); check("judge: killed after the hashes", bool(why), True)
        check("wrapper: equal", wrapper(tmp, "eq", EQUAL, 0, "UNMAPPED Foo.bar\n")[:2], (0, "fixedpoint: holds, 3 stages equal"))
        r = wrapper(tmp, "diff", DIFFER, 1); check("wrapper: stages differ", r[0], 1); check("  its last line", r[1].startswith("FAIL fixedpoint: stage 3 C differs from stage 2 C"), True)
        r = wrapper(tmp, "stop", STOPPED, 1, "UNMAPPED Foo.bar (no rule)\n"); check("wrapper: module cannot be translated", r[0], 1)
        check("  names the step and the gap", ("step c (exit 1)" in r[2], "UNMAPPED Foo.bar" in r[2]), (True, True))
        r = wrapper(tmp, "silent", "", 0); check("wrapper: silent", r[0], 1)
        root = R
        ok = "fixedpoint: holds, 3 stages equal"
        for label, text, want in (
                ("verdict fixedpoint: holds", "stage 1: %s\nstage 2: %s\nstage 3: %s\n%s" % (H, H, H, ok), "pass"),
                ("verdict fixedpoint: differs", "stage 3 C differs\nFAIL fixedpoint: stage 3 C differs from stage 2 C (first at line 7)", "fail"),
                ("verdict fixedpoint: stopped", "FAIL fixedpoint: the run stopped in step c (exit 1)", "fail"),
                ("verdict fixedpoint: 2 stages", "fixedpoint: holds, 2 stages equal", "fail"),
                ("verdict fixedpoint: no output", "", "fail")):
            check(label, verdict(tmp, root, "fixedpoint", text), want)
        if "--real" in sys.argv: real(tmp)
    print("gatesr4c: %d failed" % fails)
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
