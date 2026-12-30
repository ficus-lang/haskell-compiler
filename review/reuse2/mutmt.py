#!/usr/bin/env python3
"""REUSE2-REV: mutc.py for the MT program: in DIR/all.c (left by revmt.py, with DIR/out.txt) each uniqueness test of a drop
specialization `if (FMN_RC_READ(X) == 1) {` becomes `if (1) {`, one at a time; ASan + UBSan build, FMN_WORKERS 4, 4 and 0.
Seen = a stop, another output, or live objects.    mutmt.py DIR"""
import os, re, subprocess, sys
W = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", ".."))
d = sys.argv[1]
lines = open(os.path.join(d, "all.c")).read().split("\n"); ref = open(os.path.join(d, "out.txt")).read()
sites = [i for i, l in enumerate(lines) if re.match(r"^\s*if \(FMN_RC_READ\(v_\w+\) == 1\) \{$", l)]
seen = 0; own = 0; own_seen = 0
for i in sites:
    m = list(lines); m[i] = re.sub(r"if \(.*\) \{", "if (1) {", m[i]); open(os.path.join(d, "mm.c"), "w").write("\n".join(m))
    subprocess.run(["gcc", "-std=c99", "-ffp-contract=off", "-w", "-O1", "-g", "-fsanitize=address,undefined", "-DFMN_NO_POOL", "-DFMN_STATS", "-I", os.path.dirname(os.path.abspath(__file__)) + "/../../targets/c", os.path.join(d, "mm.c"), "-o", os.path.join(d, "mm"), "-lm", "-pthread"], capture_output=True)
    hit = False; why = ""
    for w in ("4", "4", "0"):
        try: r = subprocess.run([os.path.join(d, "mm")], capture_output=True, timeout=120, env=dict(os.environ, FMN_WORKERS=w, ASAN_OPTIONS="detect_leaks=1"))
        except subprocess.TimeoutExpired: hit = True; why = "hang"; break
        if r.returncode != 0 or r.stdout.decode() + "\n".join(l for l in r.stderr.decode().splitlines() if not l.startswith("FMN_STATS")) != ref or b" live 0 " not in r.stderr:
            hit = True; why = "exit %d workers %s" % (r.returncode, w); break
    fn = next((lines[j] for j in range(i, 0, -1) if lines[j].startswith("/* c")), "?")
    mine = "author/project" in fn
    seen += hit; own += mine; own_seen += hit and mine
    print("%s line %d %s in %s %s" % ("seen    " if hit else "NOT SEEN", i + 1, lines[i].strip(), fn[:60], why), flush=True)
print("%d uniqueness tests, %d seen; in the program's own functions %d, %d seen" % (len(sites), seen, own, own_seen))
