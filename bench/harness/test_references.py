#!/usr/bin/env python3
"""Tests of references.py, of the reference entries of run.py and of the failed rows of rowfail.py."""
import glob, hashlib, json, os, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import references
import rowfail
import run


def table(sha, tool_sha="0"):
    return {"groups": {"g": {"versions": {"gcc": "1"}, "flags": "-O3"}, "k": {"versions": {}, "flags": ""}},
            "binaries": {"a/prog": {"group": "g", "sha8": sha}},
            "per_run": [{"rows": "-koka$", "group": "k", "tool": "koka", "tool_sha8": tool_sha}]}


def write(path, data, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)
    os.chmod(path, mode)
    return hashlib.sha256(data).hexdigest()


class References(unittest.TestCase):
    def test_same_and_changed_binary(self):
        with tempfile.TemporaryDirectory() as d:
            exe = os.path.join(d, "a", "prog")
            sha = write(exe, b"one")[:8]
            got = references.lookup(table(sha), "x-c@1", exe, d)
            self.assertEqual((got["group"], got["flags"], got["sha8"]), ("g", "-O3", sha))
            self.assertNotIn("changed", got)
            write(exe, b"two")
            self.assertTrue(references.lookup(table(sha), "x-c@1", exe, d)["changed"])
            self.assertIsNone(references.lookup(table(sha), "x-firmiana", os.path.join(d, "other"), d))

    def test_built_per_run_is_checked_by_its_tool(self):
        with tempfile.TemporaryDirectory() as d:
            sha = write(os.path.join(d, "koka"), b"koka")[:8]
            got = references.lookup(table("0", sha), "m-x-koka", "/tmp/nowhere", d, work_root=d)
            self.assertEqual(got["group"], "k")
            self.assertNotIn("changed", got)
            self.assertTrue(references.lookup(table("0", "1234"), "m-x-koka", "/tmp/nowhere", d, work_root=d)["changed"])

    def test_every_reference_of_the_case_files_is_listed(self):
        listed = references.load()
        cases = []
        for path in glob.glob(os.path.join(HERE, "..", "*", "cases.json")) + [os.path.join(HERE, "gourdon.json")]:
            with open(path) as f:
                doc = json.load(f)
            cases += doc if isinstance(doc, list) else []     # layouts/cases.json is of another form
        for c in cases:
            exe = c["cmd"][0]
            if exe.startswith("{ref}/"):
                self.assertIn(exe[len("{ref}/"):], listed["binaries"], c["name"])
            elif exe.startswith("/"):
                self.assertIn(exe, listed["binaries"], c["name"])
            elif c["name"].endswith("-koka"):
                self.assertTrue(exe.endswith("-koka"), c["name"])
        for b in listed["binaries"].values():
            self.assertIn(b["group"], listed["groups"])

    def test_commit_of_a_build(self):
        with tempfile.TemporaryDirectory() as d:
            digest = write(os.path.join(d, "bin", "fmnHead"), b"compiler", 0o755)
            write(os.path.join(d, "bin", "fmnX"), b"compiler", 0o755)
            write(os.path.join(d, "bin", "BUILDS.txt"),
                  b"fmnX: perf/vec-rec 9140b439b = perf/cs9 8120a79f1 + x; sha256 00\n")
            self.assertEqual(references.compiler(os.path.join(d, "bin", "fmnHead"), d)["commit"], "9140b439b")
            write(os.path.join(d, "bin", "BUILDS.txt"), ("other: fix/a 1a2b3c4d; sha256 %s\n" % digest[:16]).encode())
            self.assertEqual(references.compiler(os.path.join(d, "bin", "fmnHead"), d)["commit"], "1a2b3c4d")

    def test_run_marks_the_row(self):
        with tempfile.TemporaryDirectory() as d:
            res = {"name": "x-c@1"}
            exe = os.path.join(d, "a", "prog")
            write(exe, b"one")
            run.add_reference(res, {"name": "x-c@1", "cmd": [exe]}, table("ffffffff"), d)
            self.assertEqual(res["note"], references.CHANGED)
            self.assertEqual(res["reference"]["group"], "g")

    def test_failed_rows_go_into_the_json(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "benchtime.json")
            with open(path, "w") as f:
                json.dump({"programs": [{"name": "a", "status": "ok"}]}, f)
            rowfail.add_to(path, [("compile-self-gcc", "exit 1: boom")])
            with open(path) as f:
                rows = json.load(f)["programs"]
            self.assertEqual(rows[1], {"name": "compile-self-gcc", "status": "failed", "error": "exit 1: boom", "runs": 0})


if __name__ == "__main__":
    unittest.main()
