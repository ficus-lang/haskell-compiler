#!/usr/bin/env python3
"""test_variant.py -- the binaries of a variant row are built with its switch, from a copy of the project:
python3 -B bench/harness/test_variant.py"""
import os, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import gate
import layouts
import variant


class Variant(unittest.TestCase):
    def test_case(self):
        ran, seen = [], {}

        def made(c_file, prog, k, stem, run):
            seen.update(c_file=c_file, prog=prog)
            return ["%s.%d" % (stem, i) for i in range(k)]

        old, layouts.firmiana_layouts = layouts.firmiana_layouts, made
        by_name = {c["name"]: (s, c) for s, c in gate.timed_cases()}
        name = "morphic-rbtree-noreusecall-firmiana"
        try:
            with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as out:
                case = variant.case(name, by_name, {"runs": 10, "layouts": 3}, "fmn", out, gate.BENCH,
                                    lambda cmd, cwd: ran.append((cmd, cwd)))
                (cmd, cwd), = ran
                self.assertEqual(cmd[:3], ["env", "FIRMIANA_NO_REUSE_CALL=1", "fmn"])
                self.assertTrue(cwd.startswith(out) and os.path.isfile(os.path.join(cwd, "src", "Main.fmn")))
                self.assertTrue(os.path.isdir(os.path.join(cwd, "..", "common", "src")))
                self.assertTrue(seen["c_file"].startswith(cwd))
        finally:
            layouts.firmiana_layouts = old
        self.assertEqual(seen["prog"], "rbtree-firmiana")     # the gaps of the base row
        self.assertEqual((case["name"], len(case["exes"]), case["metric"]), (name, 3, "kernel"))
        self.assertIn(name, case["cmd"][0])     # not the base row's program: the same bytes would stop the run
        self.assertEqual(case["expect_file"], by_name["morphic-rbtree-firmiana"][1]["expect_file"])


if __name__ == "__main__":
    unittest.main()
