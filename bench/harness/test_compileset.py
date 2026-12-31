#!/usr/bin/env python3
"""test_compileset.py -- a row of the compile set that fails does not end the set: python3 -B bench/harness/test_compileset.py

compileset.py and gate.py run for real, with a stand-in compiler, a program of one file and two C compilers, one of which
always fails; and the rows of a divided program (ccdivided.py): a program of two parts and one C file of its own, built
with gcc."""
import argparse, contextlib, io, json, os, subprocess, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import ccdivided
import compileset
import gate

# `make MAIN --output=X ...` writes X; `version` for run.py
FMN = '''#!/bin/sh
[ "$1" = version ] && { echo fake; exit 0; }
for w in "$@"; do case $w in --output=*) echo 'int main(void) { return 0; }' > "${w#--output=}";; esac; done
'''
BAD = '''#!/bin/sh
[ "$1" = --version ] && { echo bad-cc 1; exit 0; }
echo "bad-cc: this compiler always fails" >&2
exit 1
'''
# compileset.py with the stand-ins
WRAPPER = '''import os, sys
sys.dont_write_bytecode = True
sys.path.insert(0, %(here)r)
import compileset as c
d = %(tmp)r
def prog(out, compiler, a):
    home = os.path.join(out, "home")
    os.makedirs(home, exist_ok=True)
    return [("fake", d + "/project", home, ["M.fmn"], "m.c", {"sources": [], "flags": [], "libs": [], "status": 0})]
c.PINNED = d + "/fmn"
c.PROGRAMS = {"fake": prog}
c.CASES = {"fake": {"opt": "-O0", "runs": 1, "timeout": 60}}
c.MODES = [{"name": n, "firmiana": [], "env": {}, "cc": cc, "flags": []} for n, cc in (("bad", d + "/bad"), ("good", "gcc"))]
if __name__ == "__main__":
    sys.exit(c.main())
'''


class Failing(unittest.TestCase):
    def test_other_rows_timed_and_step_fails(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
            os.mkdir(os.path.join(tmp, "project"))
            files = {"fmn": FMN, "bad": BAD, "wrap.py": WRAPPER % {"here": HERE, "tmp": tmp}, "project/M.fmn": "x\n"}
            for name, text in files.items():
                with open(os.path.join(tmp, name), "w") as f:
                    f.write(text)
                os.chmod(os.path.join(tmp, name), 0o755)
            made, selection = gate.MADE, gate.selection
            gate.MADE = {"compile-": (os.path.join(tmp, "wrap.py"), 600)}
            gate.selection = lambda wanted: [("compile-fake", "", {})]
            a = argparse.Namespace(elm=os.path.join(tmp, "fmn"), script=None, logs=None, set="t", dry=True,
                                   results=os.path.join(tmp, "results"))
            said = io.StringIO()
            try:
                with tempfile.TemporaryDirectory(dir=tmp) as work, contextlib.redirect_stdout(said):
                    status = gate.benchtime(a, work)
            finally:
                gate.MADE, gate.selection = made, selection
            text = said.getvalue()
            self.assertEqual(status, 1, text)
            self.assertIn("FAIL compile-fake-bad: ", text)
            self.assertIn("this compiler always fails", text)
            self.assertIn("benchtime: 3 ok, 1 failed", text)
            run = os.listdir(a.results)[0]
            with open(os.path.join(a.results, run, "benchtime.json")) as f:
                rows = json.load(f)["programs"]
            self.assertEqual([r["name"] for r in rows],
                             ["compile-fake-haskell", "compile-fake-selfhost", "compile-fake-good", "compile-fake-bad"])
            self.assertEqual(rows[-1]["status"], "failed")
            self.assertIn("this compiler always fails", rows[-1]["error"])


# `make MAIN --output=m.c` writes m.c, and with FIRMIANA_SPLIT_C=1 also m.parts/: a program of two parts that calls own()
FMN_SPLIT = """#!/bin/sh
[ "$1" = version ] && { echo fake; exit 0; }
for w in "$@"; do case $w in --output=*)
    f=${w#--output=}
    printf 'int own(void);\\nint part(void) { return own(); }\\nint main(void) { return part(); }\\n' > "$f"
    if [ "$FIRMIANA_SPLIT_C" = 1 ]; then
        mkdir -p "${f%.c}.parts"
        printf 'int part(void);\\nint main(void) { return part(); }\\n' > "${f%.c}.parts/part00.c"
        printf 'int own(void);\\nint part(void) { return own(); }\\n' > "${f%.c}.parts/part01.c"
    else
        if [ -e "${f%.c}.parts" ]; then exit 1; fi
    fi
esac; done
"""
SPLIT_WRAPPER = """import os, sys
sys.dont_write_bytecode = True
sys.path.insert(0, %(here)r)
import compileset as c
d = %(tmp)r
def prog(out, compiler, a):
    home = os.path.join(out, "home")
    os.makedirs(home, exist_ok=True)
    return [("fake", d + "/project", home, ["M.fmn"], "m.c",
             {"sources": [d + "/own.c"], "flags": [], "libs": [], "status": 0})]
c.PINNED = d + "/fmn"
c.PROGRAMS = {"fake": prog}
c.CASES = {"fake": {"opt": "-O2", "std": [], "divided": True, "one_file": ("gcc", "-O1"), "runs": 1, "timeout": 60}}
c.MODES = [{"name": "gcc", "firmiana": [], "env": {}, "cc": "gcc", "flags": ["{opt}"], "divides": True}]
if __name__ == "__main__":
    sys.exit(c.main())
"""


def script(tmp, name, text):
    path = os.path.join(tmp, name)
    with open(path, "w") as f:
        f.write(text)
    os.chmod(path, 0o755)
    return path


class Divided(unittest.TestCase):
    def test_rows_of_the_divided_program(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
            os.mkdir(os.path.join(tmp, "project"))
            script(tmp, "fmn", FMN_SPLIT)
            script(tmp, "project/M.fmn", "x\n")
            script(tmp, "own.c", "int own(void) { return 0; }\n")
            script(tmp, "wrap.py", SPLIT_WRAPPER % {"here": HERE, "tmp": tmp})
            made, selection, jobs = gate.MADE, gate.selection, os.environ.get("FIRMIANA_CC_JOBS")
            gate.MADE = {"compile-": (os.path.join(tmp, "wrap.py"), 600)}
            gate.selection = lambda wanted: [("compile-fake", "", {})]
            os.environ["FIRMIANA_CC_JOBS"] = "2"
            a = argparse.Namespace(elm=os.path.join(tmp, "fmn"), script=None, logs=None, set="t", dry=True,
                                   results=os.path.join(tmp, "results"))
            said = io.StringIO()
            try:
                with tempfile.TemporaryDirectory(dir=tmp) as work, contextlib.redirect_stdout(said):
                    status = gate.benchtime(a, work)
            finally:
                gate.MADE, gate.selection = made, selection
                if jobs is None:
                    del os.environ["FIRMIANA_CC_JOBS"]
                else:
                    os.environ["FIRMIANA_CC_JOBS"] = jobs
            self.assertEqual(status, 0, said.getvalue())
            with open(os.path.join(a.results, os.listdir(a.results)[0], "benchtime.json")) as f:
                rows = {r["name"]: r for r in json.load(f)["programs"]}
            self.assertEqual(list(rows), ["compile-fake-haskell", "compile-fake-selfhost", "compile-fake-gcc",
                                          "compile-fake-gcc-onefile"])
            parts = rows["compile-fake-gcc"]
            self.assertIn("2 parts, -O2, 2 jobs, peak of all compilers together", parts["label"])
            self.assertIn("ccdivided.py", " ".join(parts["cmd"]))
            self.assertGreater(parts["peak_rss_kib"], 1000)
            one = rows["compile-fake-gcc-onefile"]
            self.assertIn("one file, -O1, no -std", one["label"])
            self.assertNotIn("ccdivided.py", " ".join(one["cmd"]))

    def test_which_rows_divide(self):
        case = compileset.CASES["self"]
        got = [(n, d, o) for m in compileset.MODES for n, d, o in compileset.variants(case, m)]
        self.assertEqual(got, [("gcc", True, "-O2"), ("gcc-onefile", False, "-O1"), ("clang", True, "-O2"),
                               ("tcc", False, "-O2"), ("dev", False, "-O2")])
        for m in compileset.MODES:     # a case that is one file
            self.assertEqual(compileset.variants(compileset.CASES["test1"], m), [(m["name"], False, "-O2")])

    def test_flags_of_the_parts(self):
        link = {"sources": ["k.c"], "flags": ["-Irt"], "libs": ["-lm"]}
        cmd = compileset.divided_command("gcc", ["-O2", "-mpopcnt"], ["-std=c99"], ["p.c"], link, 16, "peak")
        words = {w.split("=", 1)[0]: w.split("=", 1)[1] for w in cmd if w.startswith("--") and "=" in w}
        self.assertIn("-std=c99", words["--cc"].split())
        self.assertNotIn("-std=c99", words["--own-cc"].split())     # the kernels need POSIX
        self.assertEqual(words["--jobs"], "16")
        self.assertEqual(cmd[-3:], ["p.c", "--own", "k.c"])

    def test_jobs_as_fmn_make(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
            cpu = script(tmp, "cpu", "processor\t: 0\n" * 16)
            def jobs(kb, env={}):
                return ccdivided.jobs(script(tmp, "mem", "MemTotal: 1 kB\nMemAvailable: %d kB\n" % kb), cpu, env)
            self.assertEqual(jobs(20000000), 16)
            self.assertEqual(jobs(4000000), 6)     # (4000 - 1000) // 500
            self.assertEqual(jobs(500000), 1)
            self.assertEqual(jobs(500000, {"FIRMIANA_CC_JOBS": "3"}), 3)

    def test_a_failing_part_stops_the_build(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
            self.assertEqual(ccdivided.run_queue([["true"], ["false"], ["true"]], 2), (1, ["false"]))
            later = os.path.join(tmp, "later")
            self.assertEqual(ccdivided.run_queue([["false"], ["touch", later]], 1), (1, ["false"]))
            self.assertFalse(os.path.exists(later))


if __name__ == "__main__":
    unittest.main()
