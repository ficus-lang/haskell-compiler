#!/usr/bin/env python3
"""identity_expect.py -- the intended identity differences of a branch (GATES-identity), ficus-tests/identity-expect.txt.

Lines "PROGRAM MODE REASON..." ('#' starts a comment). PROGRAM and MODE are shell patterns (fnmatch):
  a3b-identity  PROGRAM = the suite name or the .fic file name without .fic   MODE = --rc | --no-rc
  t1a           PROGRAM = dir/File.fic (effects3/..., e2review/...)          MODE = --rc | --no-rc
  dx0           PROGRAM = counter (HTML), hello (.c and its output)          MODE = html | c | run
  iterbid, itereid  PROGRAM = dir/Name (effects2/E2Order) or a suite name        MODE = --rc | --no-rc
  t1c2          PROGRAM = the case name (ST text) or dir/File.fic             MODE = --rc | --no-rc
A difference that is listed is printed as "listed ..." and does not fail the step; one that is not listed does. On ficus (after
a merge) the file is emptied: the next branch starts from no intended difference.
A PROGRAM without any letter or digit (`*`, `*/*`) is refused: it would list every difference, also the ones nobody looked at
(INTEG-9: the two `*` lines of WIN-1 hid a wrong string literal). load() then ends the program with an error, so the step fails.

  identity_expect.py has PROGRAM MODE      exit 0 and the reason when listed, else exit 1 (for dx0/run.sh)
  identity_expect.py check                 exit 1 and the error when the file holds a refused line (for dx0/run.sh)
"""
import fnmatch, os, sys

PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "identity-expect.txt")


def load(path=None):
    out = []
    path = path or os.environ.get("IDENTITY_EXPECT") or PATH
    try:
        for number, line in enumerate(open(path, encoding="utf-8"), 1):
            line = line.split("#", 1)[0].strip()
            if not line: continue
            parts = line.split(None, 2)
            if not any(c.isalnum() for c in parts[0]):
                sys.exit("FAIL %s:%d: the PROGRAM pattern %r has no letter or digit: it would list every difference; name the programs" % (os.path.basename(path), number, parts[0]))
            if len(parts) < 2: continue
            out.append((parts[0], parts[1], parts[2] if len(parts) > 2 else "(no reason given)"))
    except OSError:
        pass
    return out


def listed(program, mode, entries=None):
    """the reason when (program, mode) is an intended difference, else None"""
    for p, m, why in load() if entries is None else entries:
        if fnmatch.fnmatchcase(program, p) and fnmatch.fnmatchcase(mode, m): return why
    return None


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "has":
        why = listed(sys.argv[2], sys.argv[3])
        if why: print(why); sys.exit(0)
        sys.exit(1)
    if sys.argv[1:] == ["check"]: load(); sys.exit(0)
    print("usage: identity_expect.py has PROGRAM MODE | check", file=sys.stderr); sys.exit(2)
