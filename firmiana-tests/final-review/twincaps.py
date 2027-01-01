#!/usr/bin/env python3
"""REV-5, suspicion (b): in generated C, the captured parameters of a function and of its twin (called by `entryN` and `entryN_own`) have the same names in
the same order. gcc sees another number of them; nothing sees other names.   twincaps.py FILE.c .."""
import re, sys

bad = n = 0
for f in sys.argv[1:]:
    c = open(f, encoding="utf-8", errors="replace").read()
    params = {m[1]: [re.sub(r".*?(\w+)$", r"\1", p.strip()) for p in m[2].split(",")] for m in re.finditer(r"^static [\w \*]*?\b(f\d+_\w+)\(([^;{}]*)\) \{", c, re.M)}
    ent = {}
    for m in re.finditer(r"^static [\w \*]*?\bentry(\d+)(r?(?:_own)?r?)\(fmn_ref self[^{]*\{\n(.*?)^\}", c, re.M | re.S):
        call = [x for x in re.findall(r"\b(f\d+_\w+)\(", m[3]) if x in params]; own = "own" in m[2]
        caps = len(set(re.findall(r"\bcv\d+\b", m[3]))) if own else None
        if call: ent.setdefault(m[1], {})[own] = (call[-1], caps)
    for k, e in ent.items():
        if len(e) != 2 or not e[True][1]: continue
        (a, _), (b, caps) = e[False], e[True]; x, y = params[a][:caps], params[b][:caps]; n += 1
        if x != y: bad += 1; print("%s entry%s: %s %s, twin %s %s" % (f, k, a, x, b, y))
print("twincaps: %d closures with a twin, %d differ" % (n, bad)); sys.exit(bad > 0)
