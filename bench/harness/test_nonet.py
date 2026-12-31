#!/usr/bin/env python3
"""test_nonet.py -- the rows that run a compiler do so without a network: python3 -B bench/harness/test_nonet.py

compileset.py and corpusjs.py run for real with a stand-in compiler that refuses to work when it can see a network
interface other than lo, so the untimed builds and the pre-build of a touch row are checked too."""
import json, os, subprocess, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import binguard
import compileset
import nonet

FMN = '''#!/bin/sh
[ "$(grep -c : /proc/net/dev)" = 1 ] || { echo "I can see a network" >&2; exit 9; }
[ "$SYSTEMD_NSS_RESOLVE_NETWORK" = 0 ] || { echo "names are asked for on the network" >&2; exit 9; }
for w in "$@"; do case $w in --output=*) echo 'int main(void) { return 0; }' > "${w#--output=}";; esac; done
echo "Compiled 1 module"
'''
# compileset.py with the stand-ins: a program of one file with one C compiler, and one corpus application
WRAPPER = '''import os, sys
sys.dont_write_bytecode = True
sys.path.insert(0, %(here)r)
import compileset as c
import corpusjs
d = %(tmp)r
def prog(out, compiler, a):
    home = os.path.join(out, "home")
    os.makedirs(home, exist_ok=True)
    return [("fake", d + "/project", home, ["M.fmn"], "m.c", {"sources": [], "flags": [], "libs": [], "status": 0})]
c.WORK = d
c.HOME_APPS = d + "/home"
c.PINNED = d + "/fmn"
c.PROGRAMS = {"fake": prog}
c.CASES = {"fake": {"opt": "-O0", "runs": 1, "timeout": 60}, "app": {"corpus": True, "runs": 1, "timeout": 60}}
c.MODES = [{"name": "gcc", "firmiana": [], "env": {}, "cc": "gcc", "flags": []}]
corpusjs.APPS = {"app": ("app", "M.elm", "M.elm")}
sys.exit(c.main())
'''


def write(path, text, mode=0o755):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    os.chmod(path, mode)


class NoNetwork(unittest.TestCase):
    def test_compiler_rows_only(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
            fmn = os.path.join(tmp, "fmn")
            write(fmn, FMN)
            write(os.path.join(tmp, "bin", "elm0193"), FMN)
            write(os.path.join(tmp, "project", "M.fmn"), "x\n")
            write(os.path.join(tmp, "corpus", "apps", "app", "M.elm"), "x\n")
            write(os.path.join(tmp, "corpus", "apps", "app", "elm.json"), "{}\n")
            os.mkdir(os.path.join(tmp, "home"))
            write(os.path.join(tmp, "wrap.py"), WRAPPER % {"here": HERE, "tmp": tmp})
            out = os.path.join(tmp, "out")
            p = subprocess.run([sys.executable, "-B", os.path.join(tmp, "wrap.py"), "--dir", out, "--compiler", fmn],
                               capture_output=True, text=True, timeout=600)
            with open(os.path.join(out, "cases.json")) as f:
                rows = {c["name"]: c for g in json.load(f).values() for c in g}
            to_c = ["compile-fake-haskell", "compile-fake-selfhost"]
            js = ["compile-app-%s-%s" % (w, k) for w in ("elm", "haskell", "selfhost") for k in ("clean", "touch")]
            self.assertEqual(sorted(rows), sorted(to_c + js + ["compile-fake-gcc"]), p.stdout + p.stderr)
            for name, case in rows.items():
                compiler = name != "compile-fake-gcc"
                self.assertEqual("unshare -rn " in case["cmd"][2], compiler, name)
                self.assertEqual("no network" in case["label"], compiler, name)
                program = binguard.identify(case)[0]
                self.assertEqual(os.path.basename(program), "gcc" if not compiler else
                                 "elm0193" if "-elm-" in name else "fmn", name)
                subprocess.run(case["prepare"], check=True, timeout=600)     # a touch row builds here
                run = subprocess.run(case["cmd"], env=dict(os.environ, **case["env"]), capture_output=True, text=True,
                                     timeout=600)
                self.assertEqual(run.stdout, "ok\n", name + run.stderr)

    def test_the_positions_are_those_of_the_plain_script(self):
        self.assertEqual(nonet.SCRIPT.replace("unshare -rn ", ""), compileset.SCRIPT)

    def test_a_machine_that_cannot(self):
        self.assertIsNone(nonet.problem())
        old, nonet.PREFIX = nonet.PREFIX, ["false"]
        try:
            self.assertIn("`false true` does not work (exit 1", nonet.problem())
        finally:
            nonet.PREFIX = old


if __name__ == "__main__":
    unittest.main()
