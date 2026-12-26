#!/usr/bin/env python3
"""AL-1: this tree's runtime in the C of a compiler built from an older one (no compiler build).

  python3 firmiana-tests/al1/splice.py IN.c OUT.c [-DNAME[=VALUE] ...] [-UNAME ...]

The single threaded text of runtime/fmn_rt.h of BASE in IN.c (bin/elmficHead is 20e8e885) is replaced by this tree's fmn_rt.h and
fmn_pool.h, in the order of Firmiana.Mono.CRuntime.prelude: with no -D or -U the C is what a compiler built from this tree writes
(firmiana-tests/examples.py checks that its C starts with the runtime files). An MT program's C is unchanged: its text is the same."""
import os, re, subprocess, sys
REPO = os.path.realpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
sys.path.insert(0, os.path.join(REPO, "runtime"))
import mt_select
BASE = "20e8e885"

def now(f): return open(os.path.join(REPO, "runtime", f), encoding="utf-8").read()
def base(f): return subprocess.run(["git", "-C", REPO, "show", "%s:runtime/%s" % (BASE, f)], capture_output=True, check=True).stdout.decode()

def splice(text, defines=()):
    mt = re.search(r"^#define FMN_MT 1$", text, re.M) is not None
    old, new = mt_select.select(base("fmn_rt.h"), mt, base), mt_select.select(now("fmn_rt.h"), mt, now)
    if text.count(old) != 1: raise SystemExit("splice.py: the %s text of %s was found %d times" % ("MT" if mt else "ST", BASE, text.count(old)))
    text = text.replace(old, new if mt else new + now("fmn_pool.h"))
    head = ["#undef " + d[2:] if d.startswith("-U") else "#define " + (d[2:].replace("=", " ", 1) if "=" in d else d[2:] + " 1") for d in defines]
    return "\n".join(head + [text])

if __name__ == "__main__":
    a = [x for x in sys.argv[1:] if not x.startswith("-")]
    t = splice(open(a[0], encoding="utf-8").read(), [x for x in sys.argv[1:] if x[:2] in ("-D", "-U")])
    open(a[1], "w", encoding="utf-8").write(t)
