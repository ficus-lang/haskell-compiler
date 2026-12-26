#!/usr/bin/env python3
"""AL-1b: OUT.VARIANTpI (I = 0, 16, 32, 48), builds of IN.VARIANT.c that differ only in where the drop loops (fmn_free_slow, fmn_free_bulk, and
fmn_free_plain and fmn_free_counted when there are) start in their 64 byte line: gcc aligns a function to 16 bytes, so in a program it is one of these by chance.

  python3 firmiana-tests/al1b/place.py CDIR OUTDIR PROGRAM VARIANT[,VARIANT...] [I,I...]"""
import re, subprocess, sys
cdir, out, prog, vs = sys.argv[1:5]; offs = (sys.argv[5] if len(sys.argv) > 5 else "0,16,32,48").split(",")
for v in vs.split(","):
    s = "%s/%s.%s.s" % (out, prog, v)
    subprocess.run(["gcc", "-std=c99", "-ffp-contract=off", "-O2", "-mpopcnt", "-w", "-S", "%s/%s.%s.c" % (cdir, prog, v), "-o", s], check=True)
    t = open(s).read()
    for i in offs:
        u, n = t, 0
        for f in ("fmn_free_slow", "fmn_free_plain", "fmn_free_counted", "fmn_free_bulk"):
            # the directives before the label place the function, those after its .size the next one
            u, k = re.subn(r"^%s:\n" % f, "\t.p2align 6\n%s%s:\n" % ("\t.skip %s,0xcc\n" % i if i != "0" else "", f), u, flags=re.M); n += k
            u = re.sub(r"^(\t\.size\t%s, .*\n)" % f, r"\1\t.p2align 6\n", u, flags=re.M)
        assert n >= 1, (prog, v)
        q = "%s/%s.%sp%s" % (out, prog, v, i)
        open(q + ".s", "w").write(u); subprocess.run(["gcc", q + ".s", "-o", q, "-pthread", "-lm"], check=True)
