#!/usr/bin/env python3
"""test_layouts.py -- tests of layouts.py and of run.py's layout rows: python3 -B bench/harness/test_layouts.py
(needs gcc and /usr/bin/time)"""
import json, os, subprocess, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import layouts

C = ('#include <stdio.h>\nstatic __attribute__((noinline)) int f(int x) { return x + 1; }\n'
     'int main(void) { printf("%d\\n", f(1)); fprintf(stderr, "kernel_ms 5\\n"); return 0; }\n')


class Layouts(unittest.TestCase):
    def test_runs_divided(self):
        self.assertEqual([layouts.per_layout(n, 6) for n in (3, 10, 18, 24, 30)], [3, 3, 3, 4, 5])
        self.assertEqual(layouts.plan(10, 3, False), [0, 1, 2, 1, 2, 0, 2, 0, 1, 0, 1, 2])
        self.assertEqual(layouts.plan(10, 3, True), [0, 1, 2])

    def test_summarize(self):
        s = [{"layout": k, "ms": ms, "noisy": False} for k, ms in ((0, 10), (0, 12), (0, 11), (1, 20), (2, 13))]
        self.assertEqual(layouts.summarize(s, 3), (13, 11, 20, 69.2))
        self.assertIsNone(layouts.summarize(s + [{"layout": 3, "ms": 1, "noisy": True}], 4))

    def test_gaps(self):
        text = "\t.text\nf:\n\tret\n\t.size\tf, .-f\n"
        self.assertEqual(layouts.gaps(text, "p", 0), text)
        self.assertEqual(layouts.gaps(text, "p", 1), layouts.gaps(text, "p", 1))
        self.assertIn(".skip", layouts.gaps(text, "p", 1) + layouts.gaps(text, "p", 2))

    def test_ref_line(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
            os.mkdir(os.path.join(tmp, "p"))
            with open(os.path.join(tmp, "p", "a.c"), "w") as f:
                f.write(C)
            with open(os.path.join(tmp, "build-ref.sh"), "w") as f:
                f.write('F="-O2"\ngcc $F $(echo -pthread) p/a.c -o build/a -lm\ngcc $F p/a.c -o build/a-b\n')
            run = lambda cmd: subprocess.run(cmd, check=True)
            exes = layouts.c_ref_layouts(tmp, "a", 2, os.path.join(tmp, "x"), run)
            self.assertEqual([subprocess.check_output([e]) for e in exes], [b"2\n", b"2\n"])
            self.assertRaises(ValueError, layouts.ref_line, os.path.join(tmp, "build-ref.sh"), "b")

    def test_row(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
            src = os.path.join(tmp, "p.c")
            with open(src, "w") as f:
                f.write(C)
            run = lambda cmd: subprocess.run(cmd, check=True)
            exes = layouts.firmiana_layouts(src, "p", 3, os.path.join(tmp, "p"), run)
            cases, out, md = (os.path.join(tmp, n) for n in ("c.json", "r.json", "r.md"))
            with open(cases, "w") as f:
                json.dump([{"name": "p", "cmd": [exes[0]], "exes": exes, "expect": "2\n", "runs": 4},
                           {"name": "q", "cmd": [exes[0]], "runs": 2, "prepare": ["true"]},
                           {"name": "k", "cmd": [exes[0]], "exes": exes, "expect": "2\n", "metric": "kernel", "runs": 3}], f)
            subprocess.run([sys.executable, "-B", os.path.join(HERE, "run.py"), "--cases", cases, "--no-load-check",
                            "--json", out, "--md", md], check=True, capture_output=True)
            with open(out) as f:
                p, q, k = json.load(f)["programs"]
            self.assertEqual((p["runs"], p["layouts"], q["runs"]), (9, 3, 2))
            self.assertEqual((k["metric"], k["median_ms"], k["spread_pct"]), ("kernel", 5, 0.0))
            self.assertGreater(k["wall_median_ms"], 0)
            self.assertNotIn("layouts", q)
            self.assertEqual(sorted(s["layout"] for s in p["samples"]), [0, 0, 0, 1, 1, 1, 2, 2, 2])
            with open(md) as f:
                text = f.read()
            self.assertIn("p (3 layouts)", text)
            self.assertIn("ONE binary, one layout: all Rust, Roc and Haskell", text)


if __name__ == "__main__":
    unittest.main()
