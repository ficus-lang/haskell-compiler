#!/usr/bin/env python3
"""table.py DIR CC PROGRAM...: the table of time.sh for one C compiler, from the DIR/PROGRAM.CC.json of bench/layouts/bench.py."""
import json, math, statistics as st, sys

OWN = ("units", "inner")  # written to show the change; the mean is also given without them, and without n-body
d, cc, programs = sys.argv[1], sys.argv[2], sys.argv[3:]


def numbers(p, variant):
    """per layout the least cycles and instructions of the rounds; then median cycles, spread, median instructions"""
    least = {}
    for _, v, k, _, cyc, ins in json.load(open("%s/%s.%s.json" % (d, p, cc))):
        if v == "%s.%s" % (variant, cc):
            c, i = least.get(k, (cyc, ins))
            least[k] = min(c, cyc), min(i, ins)
    c = [x[0] for x in least.values()]
    return st.median(c), 100 * (max(c) / min(c) - 1), st.median(x[1] for x in least.values()), len(c)


print("%-14s %9s %9s %7s   %9s %9s %7s   %7s %7s" % (cc, "Ginstr off", "on", "", "Gcyc off", "on", "", "spr off", "on"))
ratio = {}
for p in programs:
    (c0, s0, i0, k), (c1, s1, i1, _) = numbers(p, "off"), numbers(p, "on")
    ratio[p] = c1 / c0
    print("%-14s %10.3f %9.3f %+6.1f%%   %9.3f %9.3f %+6.1f%%   %6.1f%% %6.1f%%" % (p, i0, i1, 100 * (i1 / i0 - 1), c0, c1, 100 * (c1 / c0 - 1), s0, s1))
mean = lambda ps: math.exp(sum(math.log(ratio[p]) for p in ps) / len(ps))
print("%s: geometric mean of the cycle ratios %.4f (%d programs, %d layouts); slowest %+.1f%%" % (cc, mean(programs), len(programs), k, 100 * (max(ratio.values()) - 1)))
for left in (OWN, OWN + ("n-body",)):
    rest = [p for p in programs if p not in left]
    if rest and rest != programs:
        print("%s: without %s: %.4f, slowest %+.1f%%" % (cc, ", ".join(left), mean(rest), 100 * (max(ratio[p] for p in rest) - 1)))
