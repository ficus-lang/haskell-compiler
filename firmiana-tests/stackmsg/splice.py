#!/usr/bin/env python3
"""STACK-MSG: this tree's runtime in the C of a compiler built from BASE (no compiler build). Text that has it already is unchanged.

  python3 firmiana-tests/stackmsg/splice.py IN.c OUT.c

bin/ holds this as cc, gcc, clang, tcc and x86_64-w64-mingw32-clang: put first in PATH (or given with --cc), each hands the C compiler of
its name the C with this runtime. A gate then tests a runtime change with the compiler as it is."""
import os, re, subprocess, sys
REPO = os.path.realpath(os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", ".."))
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(REPO, "runtime"))
import mt_select
BASE = "b142955c3"

def now(f): return open(os.path.join(REPO, "runtime", f), encoding="utf-8").read()
def base(f): return subprocess.run(["git", "-C", REPO, "show", "%s:runtime/%s" % (BASE, f)], capture_output=True, check=True).stdout.decode()

def splice(text):
    """a program's C, or the unit of a native reactor (fmn_host_rx.c's text, the program's C in a file of its own)"""
    host, prog = "double fmn_rx_start(const fmn_rx_hooks *k, const char *flags" in text and "static void fmn_rx_reset" in text, "#ifndef FMN_WIN_OUT_H" in text
    if prog and "#ifndef FMN_STACK_H\n#define" in text or not prog and not host or "fmn_stack_host_on" in text: return text
    mt = "\n#define FMN_MT 1\n" in "\n" + text
    must = (["fmn_win.h", "fmn_rt.h"] if prog else []) + (["fmn_mt_work.h"] if "static void *fmn_mt_worker_entry" in text else []) + (["fmn_host_rx.c"] if host else [])
    for f in must:
        old, new = mt_select.select(base(f), mt, base), mt_select.select(now(f), mt, now)
        if text.count(old) != 1: raise SystemExit("splice.py: the text of %s at %s was found %d times" % (f, BASE, text.count(old)))
        text = text.replace(old, new)
    if not prog: return text
    out = base("fmn_win_out.h")
    if text.count(out) != 1: raise SystemExit("splice.py: fmn_win_out.h was found %d times" % text.count(out))
    return text.replace(out, out + now("fmn_stack.h"))

def wrapper(name):
    here = os.path.dirname(os.path.abspath(sys.argv[0]))
    dirs = [d for d in os.environ.get("PATH", "").split(os.pathsep) if d and os.path.realpath(d) != os.path.realpath(here)]
    if "mingw" in name: dirs.insert(0, os.path.join(os.environ.get("SPLICE_MINGW") or os.path.join(REPO, "..", "tools", "llvm-mingw-20261202"), "bin"))
    real = next((os.path.join(d, name) for d in dirs if os.access(os.path.join(d, name), os.X_OK)), None)
    if real is None: sys.exit("%s: not found behind the wrapper" % name)
    args, made = [real], []
    def one(a):                                               # the file to compile in its place
        t = open(a, encoding="utf-8", errors="surrogateescape").read()
        s = re.sub(r'^#define FMN_WASM_PROGRAM "([^"/]+\.c)"$', lambda m: '#define FMN_WASM_PROGRAM "%s"' % os.path.basename(one(os.path.join(os.path.dirname(a), m[1]))) if os.path.isfile(os.path.join(os.path.dirname(a), m[1])) else m[0], t, flags=re.M)
        s = splice(s)
        if s == t: return a
        p = os.path.join(os.path.dirname(a), "spl%d-%s" % (os.getpid(), os.path.basename(a)))
        open(p, "w", encoding="utf-8", errors="surrogateescape").write(s); made.append(p)
        return p
    for a in sys.argv[1:]: args.append(one(a) if a.endswith(".c") and os.path.isfile(a) else a)
    if not made: os.execv(real, args)
    try: return subprocess.run(args).returncode
    finally:
        if not os.environ.get("SPLICE_KEEP"): [os.remove(f) for f in made]

if __name__ == "__main__":
    n = os.path.basename(sys.argv[0])
    if n != "splice.py": sys.exit(wrapper(n))
    open(sys.argv[2], "w", encoding="utf-8").write(splice(open(sys.argv[1], encoding="utf-8").read()))
