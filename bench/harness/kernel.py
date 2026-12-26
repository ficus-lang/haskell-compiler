"""kernel.py -- the kernel time of one run, for a case with "metric": "kernel" (BENCH-T).

Morphic writes a JSON report to the file named by MORPHIC_PROFILE_PATH (bench/ref/morphic,
`crates/benchmark/src/main.rs`):
    {"clock_res_nanos": 1, "timings": [{"function": "...", "specializations":
        [{"total_calls": 10, "total_clock_nanos": 123456, ...}, ...]}]}
The kernel time is the sum of total_clock_nanos: one function is profiled, in all its specialisations.
The Firmiana and Koka programs print `kernel_ms T` on stderr.
"""
import json, re

PROFILE_VAR = "MORPHIC_PROFILE_PATH"
LINE = re.compile(rb"^kernel_ms ([0-9]+(?:\.[0-9]*)?(?:[eE][-+]?[0-9]+)?)\s*$", re.M)


def read(report, stderr):
    """milliseconds, from the report file if the run wrote one, else from its stderr (bytes)"""
    try:
        with open(report, "rb") as f:
            text = f.read()
    except FileNotFoundError:
        text = b""
    if text:
        try:
            times = [s["total_clock_nanos"] for t in json.loads(text)["timings"] for s in t["specializations"]]
        except (ValueError, KeyError, TypeError) as e:
            raise ValueError("bad profile report (%r): %r" % (e, text[:200]))
        if not times:
            raise ValueError("profile report without a timing: %r" % text[:200])
        return sum(times) / 1e6
    found = LINE.findall(stderr)
    if len(found) != 1:
        raise ValueError("expected one kernel_ms line on stderr, found %d" % len(found))
    return float(found[0])
