#!/usr/bin/env python3
"""AL-1b: the pool of this tree's runtime in the C of a compiler built from the base 8790a1acf (bin/firmianaE1INTEG30), ST or MT program.

  python3 firmiana-tests/al1b/splice.py IN.c OUT.c [--runtime DIR] [--base COMMIT] [-DNAME[=VALUE] ...]
--runtime: another directory than this tree's runtime/, such as the one of perf/al2. With no -D the C is what a compiler built from
that tree writes. --base: the commit whose runtime is in IN.c, when it is another one."""
import argparse, os, re, subprocess, sys
REPO = os.path.realpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
sys.path.insert(0, os.path.join(REPO, "runtime"))
import mt_select
BASE = "8790a1acf"

def base(f): return subprocess.run(["git", "-C", REPO, "show", "%s:runtime/%s" % (BASE, f)], capture_output=True, check=True).stdout.decode()

def splice(text, rt, defines=()):
    now = lambda f: open(os.path.join(rt, f), encoding="utf-8").read()
    mt = re.search(r"^#define FMN_MT 1$", text, re.M) is not None
    pairs = [(mt_select.select(base("fmn_rt.h"), mt, base), mt_select.select(now("fmn_rt.h"), mt, now))]
    if not mt: pairs.append((base("fmn_pool.h"), now("fmn_pool.h")))
    for old, new in pairs:
        if text.count(old) != 1: raise SystemExit("splice.py: a %s text of %s was found %d times" % ("MT" if mt else "ST", BASE, text.count(old)))
        text = text.replace(old, new)
    return "".join("#define %s\n" % (d.replace("=", " ", 1) if "=" in d else d + " 1") for d in defines) + text

if __name__ == "__main__":
    ap = argparse.ArgumentParser(); ap.add_argument("src"); ap.add_argument("out"); ap.add_argument("--runtime", default=os.path.join(REPO, "runtime"))
    ap.add_argument("-D", action="append", default=[], dest="d")
    ap.add_argument("--base", default=BASE)
    a = ap.parse_args(); BASE = a.base
    t = splice(open(a.src, encoding="utf-8").read(), a.runtime, a.d)
    open(a.out, "w", encoding="utf-8").write(t)
