#!/usr/bin/env python3
"""Tests of morphic/roc.py and of the rows of the set roc (BENCH-ROC). No Roc compiler is needed."""
import json, os, sys, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "morphic"))
sys.dont_write_bytecode = True
import gate
import roc


class Roc(unittest.TestCase):
    def test_the_case_of_a_row(self):
        for row, name in [("morphic-rbtree-roc-native", "rbtree"), ("morphic-parse_json-adapted-roc", "parse_json-adapted"),
                          ("morphic-parse_json-adapted-firmiana", "parse_json-adapted"), ("json-comb-roc-nightly", "json-comb"),
                          ("json-comb-firmiana", "json-comb"), ("morphic-rbtree_ck-bi", "rbtree_ck")]:
            self.assertEqual(roc.program_of_row(row), name)

    def test_the_folders(self):
        for name in ["rbtree", "deriv", "parse_json", "parse_json-adapted", "json-comb"]:
            self.assertTrue(roc.roc_dir(name), name)
            self.assertTrue(os.path.isfile(os.path.join(roc.firmiana_dir(name), "elm.json")), name)
            self.assertTrue(os.path.isfile(os.path.join(roc.case_dir(name), "expected.txt")), name)
        self.assertIsNone(roc.roc_dir("cfold"))

    def test_every_row_of_the_set_has_its_case(self):
        names = {c["name"] for _, c in gate.timed_cases()}
        rows = gate.selection("roc")
        for name, _, _ in rows:
            self.assertIn(name, names)
        for name, _, _ in rows:     # every Roc row stands beside the Firmiana row of its program
            if name.startswith(("morphic-", "json-comb-")) and name.endswith(tuple("-" + m for m in roc.MODES)):
                prefix = name[:name.rindex("-roc")]
                self.assertIn(prefix + "-firmiana", [r[0] for r in rows], name)


if __name__ == "__main__":
    unittest.main()
