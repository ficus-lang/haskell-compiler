#!/usr/bin/env python3
"""test_dry_set5.py -- dry-set5.sh goes on after a set that fails: python3 -B bench/harness/test_dry_set5.py

dry-set5.sh runs for real, with a stand-in for gate.py."""
import os, subprocess, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
GATE = '''import sys
a = sys.argv
name = a[a.index("--set") + 1]
print("ARGS", " ".join(a[1:]))
if name == "bad":
    print("FAIL no such set")
    sys.exit(1)
print("benchtime: set %s, 1 cases, all programs built" % name, flush=True)
'''


class DrySet5(unittest.TestCase):
    def test_a_failed_set_does_not_stop_the_others(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
            gate = os.path.join(tmp, "gate.py")
            with open(gate, "w") as f:
                f.write(GATE)
            env = dict(os.environ, BIN="/bin/true", OUT=os.path.join(tmp, "out"), GATE_PY=gate, CLAUDE_CODE_TMPDIR=tmp)
            p = subprocess.run(["sh", os.path.join(HERE, "dry-set5.sh"), "one:a,b@8", "bad", "two"], env=env,
                               capture_output=True, text=True, timeout=60)
            self.assertEqual(p.returncode, 1, p.stdout + p.stderr)
            self.assertIn("set one: exit 0, builds 0.0 min, runs 0.0 min", p.stdout)
            self.assertIn("set bad: exit 1, builds 0.0 min, runs - min", p.stdout)
            self.assertIn("set two: exit 0, builds 0.0 min, runs 0.0 min", p.stdout)
            self.assertIn("3 sets, 1 failed", p.stdout)
            self.assertIn("--rows a,b@8", p.stdout)
            self.assertIn("--logs %s/out/benchtime-two --dry" % tmp, p.stdout)
            self.assertEqual([n for n in os.listdir(tmp) if n.startswith("set5-dry.")], [])     # scratch removed


if __name__ == "__main__":
    unittest.main()
