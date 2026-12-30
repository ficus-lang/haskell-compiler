#!/usr/bin/env python3
"""test_binguard.py -- every row times its own program (BENCH-SET5-REDO): python3 -B bench/harness/test_binguard.py
(needs gcc and /usr/bin/time)"""
import hashlib, json, os, subprocess, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import gate

C = '#include <stdio.h>\nint main(void) { puts("%s"); return 0; }\n'


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    return path


def sha8(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()[:8]


class LayoutNames(unittest.TestCase):
    """the fault of BENCH-SET5: the C reference binary-trees found our layout binaries and timed them"""

    def test_the_c_reference_has_layouts_of_its_own(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
            ref = os.path.join(tmp, "bench", "ref", "clbg")
            write(os.path.join(ref, "t.c"), C % "c")
            write(os.path.join(ref, "build-ref.sh"), 'F="-O2"\ngcc $F t.c -o build/binary-trees\n')
            ours = write(os.path.join(tmp, "ours.c"), C % "ours")
            old = gate.WORK, gate.c_file, gate.capped
            gate.WORK, gate.c_file = tmp, lambda suite, prog, out: ours
            gate.capped = lambda cmd, limit, cwd=None: subprocess.run(cmd, cwd=cwd, check=True)
            try:
                a = gate.layout_exes("clbg", {"name": "clbg-binary-trees-firmiana", "lang": "firmiana",
                                              "cmd": ["{dir}/binary-trees", "21"]}, 3, tmp)
                b = gate.layout_exes("clbg", {"name": "clbg-binary-trees-c", "lang": "c",
                                              "cmd": ["{ref}/clbg/build/binary-trees", "21"]}, 3, tmp)
            finally:
                gate.WORK, gate.c_file, gate.capped = old
            self.assertEqual([subprocess.check_output([e]) for e in a], [b"ours\n"] * 3)
            self.assertEqual([subprocess.check_output([e]) for e in b], [b"c\n"] * 3)


class Guard(unittest.TestCase):
    def run_cases(self, tmp, cases):
        path, out = os.path.join(tmp, "c.json"), os.path.join(tmp, "r.json")
        with open(path, "w") as f:
            json.dump(cases, f)
        p = subprocess.run([sys.executable, "-B", os.path.join(HERE, "run.py"), "--cases", path, "--dry",
                            "--json", out, "--md", os.path.join(tmp, "r.md")], capture_output=True, text=True)
        rows = None
        if os.path.exists(out):
            with open(out) as f:
                rows = json.load(f)["programs"]
        return p, rows

    def programs(self, tmp):
        exe = os.path.join(tmp, "ours")
        subprocess.run(["gcc", "-x", "c", "-", "-o", exe], input=C % "x", text=True, check=True)
        copy = os.path.join(tmp, "theirs")
        with open(exe, "rb") as f, open(copy, "wb") as g:
            g.write(f.read())
        os.chmod(copy, 0o755)
        return exe, copy

    def test_the_same_binary_in_two_programs_stops_the_run(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
            exe, copy = self.programs(tmp)
            for cases in ([{"name": "a", "lang": "firmiana", "cmd": [exe]}, {"name": "b", "lang": "c", "cmd": [copy]}],
                          [{"name": "a", "lang": "firmiana", "cmd": [exe]}, {"name": "b", "lang": "c", "cmd": [exe]}],
                          [{"name": "a", "cmd": ["a"], "exes": [exe]}, {"name": "b", "cmd": ["b"], "exes": [copy]}]):
                p, rows = self.run_cases(tmp, cases)
                self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
                self.assertIn("FAIL a and b run the same binary (sha8 %s)" % sha8(exe), p.stdout)
                self.assertIsNone(rows)

    def test_rows_of_one_program_and_equal_text_pass_and_the_sha8_is_recorded(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
            exe, copy = self.programs(tmp)
            a = write(os.path.join(tmp, "a.js"), "console.log('x')\n")
            b = write(os.path.join(tmp, "b.js"), "console.log('x')\n")     # our JavaScript is Elm's, byte for byte
            p, rows = self.run_cases(tmp, [
                {"name": "p", "lang": "firmiana", "threads": [1, 2], "cmd": [exe]},
                {"name": "l", "lang": "firmiana", "cmd": [exe], "exes": [exe, copy]},
                {"name": "j", "cmd": ["node", a]},
                {"name": "k", "cmd": ["node", b]},
                {"name": "m", "cmd": ["sh", "-c", '"$2"', tmp, "exe", exe]}])
            self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
            self.assertEqual({r["name"]: r["bin_sha8"] for r in rows},
                             {"p@1": [sha8(exe)], "p@2": [sha8(exe)], "l": [sha8(exe)] * 2, "j": [sha8(a)],
                              "k": [sha8(b)], "m": [sha8(exe)]})


if __name__ == "__main__":
    unittest.main()
