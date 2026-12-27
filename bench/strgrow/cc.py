#!/usr/bin/env python3
"""The C compiler for time.sh: clang, keeps the assembly of each file and the link command in $SAVE (time.sh makes the layouts from them)."""
import json, os, subprocess, sys
CLANG = os.environ.get("CLANG", "/usr/bin/clang"); a = sys.argv[1:]; save = os.environ["SAVE"]
if "-c" in a and "-o" in a:
    o = a[a.index("-o") + 1]; s = os.path.join(save, "%s.s" % os.path.abspath(o).replace("/", "%"))
    b = [x for x in a if x != "-c"]; b[b.index("-o") + 1] = s
    sys.exit(subprocess.run([CLANG, "-S", *b]).returncode or subprocess.run([CLANG, "-c", s, "-o", o]).returncode)
if any(x.endswith(".o") for x in a): json.dump([os.getcwd(), a], open(os.path.join(save, "link.json"), "w"))
os.execvp(CLANG, [CLANG, *a])
