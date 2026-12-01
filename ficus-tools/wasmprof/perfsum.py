#!/usr/bin/env python3
"""W4 (docs/WASM-DESIGN.md section 5): cycles per function of one or more `perf record -e cycles:u` files.

  perfsum.py [--top 8] LABEL=perf.data ...

Prints, per file, the top functions with their cycles (millions) and share of the user cycles, then a table of the
functions that are in the top of any file, one column per file. A wasmtime file must have been recorded with
`wasmtime run --profile=perfmap` (the JIT names come from /tmp/perf-PID.map, which must still exist when this runs).
"""
import argparse, collections, subprocess, sys


def cycles(path):
    out = subprocess.run(["perf", "script", "-i", path, "-F", "period,ip,sym"], capture_output=True, text=True).stdout
    c = collections.Counter()
    for line in out.splitlines():
        parts = line.split(None, 2)   # period, ip, symbol (the symbol may contain spaces)
        if len(parts) < 2 or not parts[0].isdigit(): continue
        c[parts[2].strip() if len(parts) > 2 else "[unknown]"] += int(parts[0])
    return c


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--top", type=int, default=8)
    ap.add_argument("files", nargs="+", help="LABEL=perf.data")
    a = ap.parse_args()
    data = []
    for f in a.files:
        label, _, path = f.partition("=")
        data.append((label, cycles(path)))
    keys = []
    for label, c in data:
        tot = sum(c.values())
        print("== %s: %.0fM user cycles" % (label, tot / 1e6))
        for sym, v in c.most_common(a.top):
            print("  %8.0fM %5.1f%%  %s" % (v / 1e6, 100.0 * v / tot, sym))
            if sym not in keys: keys.append(sym)
    print("\n%-28s" % "function (M cycles)" + "".join("%12s" % l for l, _ in data))
    for k in keys:
        print("%-28s" % k[:28] + "".join("%12.0f" % (c.get(k, 0) / 1e6) for _, c in data))
    print("%-28s" % "total" + "".join("%12.0f" % (sum(c.values()) / 1e6) for _, c in data))
    return 0


if __name__ == "__main__":
    sys.exit(main())
