#!/usr/bin/env python3
"""taken.py DIR -- PT-1: how often the test before each loop of DIR/steps.c holds (sieve 1e10 and Gourdon 1e15, side by side)."""
import os, re, subprocess, sys
d = sys.argv[1]; t = open(d + "/steps.c").read(); names = []
def one(m):
    f = re.findall(r"^static [\w ]+? (f\d+_\w+)\(", t[:m.start()], re.M)[-1]
    names.append(f); i = len(names) - 1
    x, end = re.match(r"RG_\w+\((\w+), (\w+)", m[1]).groups()
    turns = "%s >= %s" % (x, end) if m[1].startswith("RG_DOWN") else "%s < %s" % (x, end)
    return "if (rg_count(%d, (%s), %s))" % (i, m[1], turns)
u = re.sub(r"if \(__builtin_expect\((RG_\w+\(.*), 1\)\)(?= \{\n)", one, t)
n = len(names)
head = ('static long rg_n[%d][3];\nstatic inline int rg_count(int i, int c, int turns) { rg_n[i][c ? 1 : turns ? 0 : 2]++; return c; }\nstatic const char *rg_name[] = { %s };\n'
     '__attribute__((destructor)) static void rg_report(void) { for (int i = 0; i < %d; i++) if (rg_n[i][0] + rg_n[i][1] + rg_n[i][2]) fprintf(stderr, "  %%-20s holds %%11ld  fails %%9ld  no turns %%9ld\\n", rg_name[i], rg_n[i][1], rg_n[i][0], rg_n[i][2]); }\n'
     % (n, ", ".join('"%s"' % x for x in names), n))
u = u.replace('#define RG_YES(', head + '#define RG_YES(', 1)          # after the runtime's own includes
open(d + "/taken.c", "w").write(u)
subprocess.run(["gcc", "-std=c99", "-O2", "-mpopcnt", "-ffp-contract=off", d + "/taken.c", "-o", d + "/taken", "-lm", "-lpthread"], check=True)
runs = [(a, subprocess.Popen([d + "/taken"] + a, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=dict(os.environ, FIC_WORKERS="0")))
        for a in (["-s", "10000000000"], ["1000000000000000"])]
for a, p in runs:
    o, e = p.communicate(); print(" ".join(a), "=", o.split()[0]); print(e, end="")
