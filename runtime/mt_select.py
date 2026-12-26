#!/usr/bin/env python3
"""T1c-1: the runtime text of an ST or an MT program (the rule of Firmiana.Mono.Embed, for the runtime tests and examples.py).

  python3 runtime/mt_select.py st FILE.h > OUT.h       # the ST text: every FMN_MT group replaced by its ST branch
  python3 runtime/mt_select.py mt FILE.h > OUT.h       # the MT text: every group replaced by its MT branch, the fmn_mt_*.h files
                                                       # it includes put in place of their #include lines
A group is the lines `#ifndef FMN_MT`, the ST branch, `#else`, the MT branch, `#endif`, the directives matched by nesting (each at the
start of a line). In the MT branch a line `#include "fmn_mt_NAME.h"` is replaced by that file of runtime/. Exit 1 on a group that is
not closed, a nested FMN_MT group, or a missing file."""
import os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
INCLUDE = re.compile(r'^#include "(fmn_mt_[a-z0-9_]+\.h)"$')


def _directive(line):
    s = line.lstrip()
    if not s.startswith("#"): return None
    w = s[1:].lstrip().split(None, 1)
    return w[0] if w else None


def select(text, mt, read=lambda f: open(os.path.join(HERE, f), encoding="utf-8").read()):
    lines, out, i = text.split("\n"), [], 0
    while i < len(lines):
        if lines[i] != "#ifndef FMN_MT":
            out.append(lines[i]); i += 1; continue
        depth, j, els = 0, i + 1, None
        while True:
            if j >= len(lines): raise SystemExit("mt_select: a FMN_MT group at line %d is not closed" % (i + 1))
            d = _directive(lines[j])
            if lines[j] == "#ifndef FMN_MT": raise SystemExit("mt_select: a FMN_MT group inside another at line %d" % (j + 1))
            if d in ("if", "ifdef", "ifndef"): depth += 1
            elif d == "endif":
                if depth == 0: break
                depth -= 1
            elif d == "else" and depth == 0: els = j
            j += 1
        if els is None: raise SystemExit("mt_select: the FMN_MT group at line %d has no #else" % (i + 1))
        if not mt: out.extend(lines[i + 1:els])
        else:
            for l in lines[els + 1:j]:
                m = INCLUDE.match(l)
                if m:
                    t = read(m.group(1))
                    out.extend((t[:-1] if t.endswith("\n") else t).split("\n"))
                else: out.append(l)
        i = j + 1
    return "\n".join(out)


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in ("st", "mt"): raise SystemExit(__doc__)
    sys.stdout.write(select(open(sys.argv[2], encoding="utf-8").read(), sys.argv[1] == "mt"))
