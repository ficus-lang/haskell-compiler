#!/usr/bin/env python3
"""test_warmup.py -- tests of warmup.py and of run.py --warmup: python3 -B bench/harness/test_warmup.py
(needs /usr/bin/time; about 6 s)"""
import json, os, subprocess, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import warmup


def fake(speed):
    """a machine whose chunk takes speed(elapsed seconds) ms: (work, clock)"""
    now = [0.0]

    def work():
        ms = speed(now[0])
        now[0] += ms / 1e3
        return ms

    return work, lambda: now[0]


class Warm(unittest.TestCase):
    def test_goes_on_past_a_slow_start(self):
        work, clock = fake(lambda t: 30 if t < 4.5 else 20)
        w = warmup.warm(work=work, clock=clock)
        self.assertTrue(w["steady"])
        self.assertTrue(6 < w["seconds"] < 8, w["seconds"])     # not at MIN_S, where old and new speed are mixed
        self.assertEqual((w["group_median_ms"][0], w["group_median_ms"][-1]), (30, 20))

    def test_at_least_the_minimum(self):
        work, clock = fake(lambda t: 20)
        self.assertAlmostEqual(warmup.warm(work=work, clock=clock)["seconds"], warmup.MIN_S, delta=0.1)

    def test_stops_at_the_limit(self):
        work, clock = fake(lambda t: 20 + 5 * (int(t) % 2))
        w = warmup.warm(work=work, clock=clock)
        self.assertFalse(w["steady"])
        self.assertAlmostEqual(w["seconds"], warmup.MAX_S, delta=0.1)
        self.assertIn("NOT steady", warmup.line(w))

    def test_run_records_it(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as tmp:
            out = os.path.join(tmp, "r.json")
            p = subprocess.run([sys.executable, "-B", os.path.join(HERE, "run.py"), "--runs", "1", "--no-load-check",
                                "--warmup", "--json", out, "--md", os.path.join(tmp, "r.md"), "--name", "t", "--",
                                "true"], check=True, capture_output=True, text=True)
            with open(out) as f:
                w = json.load(f)["environment"]["warmup"]
            self.assertGreaterEqual(w["seconds"], warmup.MIN_S)
            self.assertIn("warm-up: ", p.stdout)


if __name__ == "__main__":
    unittest.main()
