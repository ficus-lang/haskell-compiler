#!/usr/bin/env python3
"""profile.py EXE PERF.data [MIN%] -- shares of cycles by the inline chain of generated functions (innermost first).
The clones of one function are kept apart by their number. For the table of loops in docs/notes/PT-1.md."""
import collections, re, subprocess, sys
exe, data = sys.argv[1], sys.argv[2]
least = float(sys.argv[3]) if len(sys.argv) > 3 else 0.7
raw = subprocess.run(["perf", "script", "-i", data, "-F", "ip,sym,symoff"], capture_output=True, text=True).stdout
base = {}
for l in subprocess.run(["nm", exe], capture_output=True, text=True).stdout.splitlines():
    p = l.split()
    if len(p) == 3: base[p[2]] = int(p[0], 16)
hits = collections.Counter()
for l in raw.splitlines():
    m = re.match(r"\s*[0-9a-f]+ (\S+)\+0x([0-9a-f]+)", l)
    hits[base[m[1]] + int(m[2], 16) if m and m[1] in base else None] += 1
total = sum(hits.values())
ips = [i for i in hits if i is not None]
out = subprocess.run(["addr2line", "-a", "-f", "-i", "-e", exe], input="\n".join(map(hex, ips)), capture_output=True, text=True).stdout
chains, cur = {}, None
lines = out.splitlines(); k = 0
while k < len(lines):
    if lines[k].startswith("0x"): cur = int(lines[k], 16); chains[cur] = []; k += 1
    else: chains[cur].append(lines[k]); k += 2
by = collections.Counter()
for i in ips: by[" < ".join(re.sub(r"\.(isra|constprop|part|cold)\S*", "", f) for f in chains[i])] += hits[i]
by["(outside the program)"] = hits[None]
for c, n in by.most_common():
    if 100 * n / total >= least: print("%5.1f%%  %s" % (100 * n / total, c))
