#!/usr/bin/env python3
"""gatesr4c_test.py -- proofs of the GATES-R4c step `fixedpoint` without the 20 minutes: fixedpoint_gate.py on stand-ins for
fixedpoint.py (stages equal, stages differ, a step that stops because a module could not be translated, no hashes), the real
fixedpoint.py on stand-in compilers (--from 3: stage 3's C made by a script), and gateverdict.py on made-up step logs.
python3 ficus-tests/gatesr4c_test.py [--real]"""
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


EQUAL = "".join("stage %d C: 10 bytes, sha256 %s\n" % (n, H) for n in (1, 2, 3)) + "ok   stage 2 C = stage 1 C\nok   stage 3 C = stage 2 C\n" \
    + "".join("stage %d: %s\n" % (n, H) for n in (1, 2, 3)) + "fixedpoint: holds\n"
DIFFER = ("ok   stage 2 C = stage 1 C\nFAIL stage 3 C differs from stage 2 C, first at line 7:\n  b'a'\n  b'b'\n"
          + "".join("stage %d: %s\n" % (n, H if n < 3 else G) for n in (1, 2, 3)) + "fixedpoint: 1 failed\n")
STOPPED = ("translate   exit 2  CPU 30.0 s  peak 2000 MB  elapsed 31.0 s\nc          exit 1  CPU 5.0 s  peak 900 MB  elapsed 6.0 s\n"
           "src/Foo/NewModule.fic:3:1 -- UNKNOWN IMPORT\n")
STOP2 = "stage2_make: exit 1\nthe C of stage 2 could not be made\n"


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
    """fixedpoint.py itself: stages 1 and 2 are made-up files, stage 3's C comes from a stand-in `ficus-e1 make`"""
    for label, c3, want in (("same C", "same", 0), ("another C", "other", 1)):
        w = os.path.join(tmp, "real_" + label.split()[0] + c3)
        for n in (1, 2):
            d = os.path.join(w, "stage%d" % n, "project"); os.makedirs(d)
            open(os.path.join(d, "ficus-e1.c"), "w").write("int main(void){return 0;}\n")
        os.makedirs(os.path.join(w, "stage1", "translated")); os.makedirs(os.path.join(w, "stage1", "lib"))
        exe = os.path.join(w, "stage2", "project", "ficus-e1")
        open(exe, "w").write("#!/bin/sh\nif [ %s = same ]; then echo 'int main(void){return 0;}' > ficus-e1.c; else echo 'int main(void){return 1;}' > ficus-e1.c; fi\n" % c3)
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
        check("judge: translate/c stop", [any("step c (exit 1)" in w for w in why), any("UNMAPPED Foo.bar" in w for w in why)], [True, True])
        why, h = fg.judge(1, STOP2); check("judge: stage 2 make stops", any("step stage2_make (exit 1)" in w for w in why), True)
        why, h = fg.judge(0, "fixedpoint: holds\n"); check("judge: no hashes", any("0 of 3" in w for w in why), True)
        why, h = fg.judge(0, EQUAL.replace(H + "\nfixedpoint", G + "\nfixedpoint")); check("judge: hashes unequal, exit 0", bool(why), True)
        why, h = fg.judge(0, EQUAL.replace("fixedpoint: holds\n", "")); check("judge: no 'holds' line", bool(why), True)
        why, h = fg.judge(137, EQUAL); check("judge: killed after the hashes", bool(why), True)
        check("wrapper: equal", wrapper(tmp, "eq", EQUAL, 0)[:2], (0, "fixedpoint: holds, 3 stages equal"))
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
