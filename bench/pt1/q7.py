#!/usr/bin/env python3
"""q7.py OLD.c NEW.c OUTDIR -- PT-1, question 7: the C of countsplit from elmficH921cf155 (OLD) and elmficRTPERF1b (NEW), and two hybrids:
q7-old+shr  OLD with NEW's fic_bw_shr and fic_bw64_shr (RT-PERF1 part 5);  q7-new-shr  NEW with OLD's."""
import re, sys
old, new, out = open(sys.argv[1]).read(), open(sys.argv[2]).read(), sys.argv[3]
line = {f: re.compile(r"^static int64_t %s\(.*$" % f, re.M) for f in ("fic_bw_shr", "fic_bw64_shr")}
def swap(a, b):
    for r in line.values():
        assert len(r.findall(a)) == 1 == len(r.findall(b))
        a = r.sub(lambda _: r.search(b)[0], a)
    return a
for name, text in (("q7-old", old), ("q7-new", new), ("q7-old+shr", swap(old, new)), ("q7-new-shr", swap(new, old))):
    open("%s/%s.c" % (out, name), "w").write(text)
