#!/usr/bin/env python3
"""rates.py RESULTS.json -- the rates of the tasks set (BENCH-MT), from the benchtime.json of a run.

  ping-pong: switches per second = 2 * rounds / median seconds (a round is a ping and a pong: two switches)
  spawn:     spawns per second   = count / median seconds; peak memory is the peak RSS of the process
"""
import json, re, sys


def main():
    with open(sys.argv[1]) as f:
        programs = json.load(f)["programs"]
    print("%-28s %10s %14s %12s" % ("case", "median ms", "rate /s", "peak MiB"))
    for p in programs:
        m = re.match(r"tasks-(pingpong|spawn)-", p["name"])
        if not m or "median_ms" not in p:
            continue
        count = int(next(w for w in p["cmd"] if w.isdigit()))
        rate = (2 if m.group(1) == "pingpong" else 1) * count / (p["median_ms"] / 1e3)
        print("%-28s %10.1f %14.0f %12.1f" % (p["name"], p["median_ms"], rate, p["peak_rss_kib"] / 1024))


if __name__ == "__main__":
    main()
