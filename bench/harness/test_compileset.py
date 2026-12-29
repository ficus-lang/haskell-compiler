#!/usr/bin/env python3
"""test_compileset.py -- a row of the compile set that fails does not end the set: python3 -B bench/harness/test_compileset.py

compileset.py and gate.py run for real, with a stand-in compiler, a program of one file and two C compilers, one of which
always fails."""
import argparse, contextlib, io, json, os, subprocess, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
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


if __name__ == "__main__":
    unittest.main()
