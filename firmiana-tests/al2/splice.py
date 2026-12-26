#!/usr/bin/env python3
"""AL-2: this tree's MT runtime in the C of a compiler built from the base (no compiler build): firmiana-tests/al1/splice.py with the base
8790a1acf (bin/firmianaE1INTEG30, bin/elmficINTEG30). The C of a single threaded program is unchanged: its text is the same.

  python3 firmiana-tests/al2/splice.py IN.c OUT.c [-DNAME[=VALUE] ...] [-UNAME ...]"""
import os, re, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "al1"))
import splice as al1
al1.BASE = "8790a1acf"

def splice(text, defines=()):
    if re.search(r"^#define FMN_MT 1$", text, re.M): return al1.splice(text, defines)
    if defines: raise SystemExit("splice.py: not an MT program")
    return text

if __name__ == "__main__":
    a = [x for x in sys.argv[1:] if not x.startswith("-")]
    t = splice(open(a[0], encoding="utf-8").read(), [x for x in sys.argv[1:] if x[:2] in ("-D", "-U")])
    open(a[1], "w", encoding="utf-8").write(t)
