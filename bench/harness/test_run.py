#!/usr/bin/env python3
"""test_run.py -- tests of run.py and noise.py (BENCH-FAIR8): python3 -B bench/harness/test_run.py (needs /usr/bin/time)"""
import json, os, subprocess, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import noise


class Noise(unittest.TestCase):
    def test_limit(self):
        self.assertEqual([noise.limit_pct(5.0, t) for t in (None, 1, 2, 4, 8, 16)], [5.0, 5.0, 5.0, 8.0, 16.0, 32.0])
        self.assertEqual(noise.limit_pct(1.0, 1), 1.0)      # --noise is the one thread value
        self.assertEqual(noise.limit_pct(20.0, 8), 20.0)

    def test_noisy(self):
        self.assertFalse(noise.is_noisy(160, 1000, 16.0, 10))
        self.assertTrue(noise.is_noisy(161, 1000, 16.0, 10))
        self.assertFalse(noise.is_noisy(20, 100, 5.0, 10))    # under NOISE_TICKS

    def test_cpu_fields(self):
        samples = [{"noisy": False}, {"noisy": True}, {"noisy": False}]
        times = [(800, 100), (10, 100), (600, 100)]
        self.assertEqual(noise.cpu_fields(samples, times), {"cpu_ms": 700, "cores_busy": 7.0})
        self.assertEqual(noise.cpu_fields([{"noisy": True}], [(150, 100)]), {"cpu_ms": 150, "cores_busy": 1.5})


class Run(unittest.TestCase):
    def test_columns(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
            out, md = os.path.join(tmp, "r.json"), os.path.join(tmp, "r.md")
            busy = "import time\nt = time.process_time()\nwhile time.process_time() - t < 0.2: pass\nprint(1)"
            subprocess.run([sys.executable, "-B", os.path.join(HERE, "run.py"), "--runs", "2", "--no-load-check",
                            "--json", out, "--md", md, "--name", "busy", "--", sys.executable, "-c", busy],
                           check=True, capture_output=True)
            with open(out) as f:
                row = json.load(f)["programs"][0]
            self.assertGreaterEqual(row["cpu_ms"], 190)
            self.assertTrue(0 < row["cores_busy"] <= 1.1, row["cores_busy"])
            self.assertEqual(row["noise_limit_pct"], 5.0)
            self.assertEqual([("cpu_ms" in s) for s in row["samples"]], [True, True])
            with open(md) as f:
                table = [l for l in f.read().split("\n") if l.startswith("|")]
            self.assertIn("| CPU ms | cores busy |", table[0])
            self.assertEqual(len({l.count("|") for l in table}), 1)


if __name__ == "__main__":
    unittest.main()
