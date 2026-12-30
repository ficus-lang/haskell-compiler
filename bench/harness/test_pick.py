#!/usr/bin/env python3
"""test_pick.py -- a line of a set names a made group or one of its cases: python3 -B bench/harness/test_pick.py"""
import json, os, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import gate

BUILT = {"compile-dx0": ["compile-dx0-hello-gcc", "compile-dx0-hello-selfhost", "compile-dx0-hello-tcc"],
         "compile-elmc": ["compile-elmc-elm-clean", "compile-elmc-elm-touch"]}


class Pick(unittest.TestCase):
    def made(self, names, failed=()):
        """gate.made_cases with a stand-in for compileset.py: (its result, the failures, the groups it was asked for)"""
        asked = []

        def script(cmd, limit, cwd=None):
            work, only = cmd[cmd.index("--dir") + 1], cmd[cmd.index("--only") + 1].split(",")
            asked.extend(only)
            os.makedirs(work, exist_ok=True)
            bad = {row for row, _ in failed}
            with open(os.path.join(work, "cases.json"), "w") as f:
                json.dump({g: [{"name": n} for n in BUILT[g] if n not in bad] for g in only}, f)
            with open(os.path.join(work, "failed.json"), "w") as f:
                json.dump(list(failed), f)

        old, gate.capped = gate.capped, script
        try:
            with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
                listed = []
                res = gate.made_cases(names, "fmn", tmp, listed)
        finally:
            gate.capped = old
        return {k: [c["name"] for c in v] for k, v in res.items()}, [row for row, _ in listed], asked

    def test_single_cases(self):
        names = ["compile-dx0-hello-gcc", "compile-dx0-hello-selfhost", "compile-elmc-elm-clean"]
        res, bad, asked = self.made(names)
        self.assertEqual(res, {n: [n] for n in names})
        self.assertEqual((bad, asked), ([], ["compile-dx0", "compile-elmc"]))

    def test_a_whole_group(self):
        res, bad, _ = self.made(["compile-elmc"])
        self.assertEqual(res, {"compile-elmc": BUILT["compile-elmc"]})
        self.assertEqual(bad, [])

    def test_failures(self):
        failed = [("compile-dx0-hello-gcc", "exit 1"), ("compile-dx0-hello-tcc", "exit 1")]
        res, bad, _ = self.made(["compile-dx0-hello-gcc", "compile-dx0-hello-selfhost"], failed)
        self.assertEqual(res["compile-dx0-hello-gcc"], [])
        self.assertEqual(bad, ["compile-dx0-hello-gcc"])     # not the row that was not asked for
        self.assertEqual(self.made(["compile-dx0"], failed)[1], ["compile-dx0-hello-gcc", "compile-dx0-hello-tcc"])

    def test_a_case_that_does_not_exist_fails(self):
        self.assertEqual(self.made(["compile-elmc-nothing"])[1], ["compile-elmc-nothing"])


if __name__ == "__main__":
    unittest.main()
