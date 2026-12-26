#!/usr/bin/env python3
"""AL-1: C of elmficAL1 against elmficHead's: program text, runtime text, whole MT text; objects with -DFMN_NO_BITMAP_POOL.
Run from the worktree root: python3 firmiana-tests/al1/cmpc.py AL1 HEAD ELM_HOME WORKDIR [EXTRA.fmn ...]   (ONLY=regex: some programs)"""
import concurrent.futures as cf, glob, hashlib, os, re, shutil, subprocess, sys, tempfile
R = os.getcwd(); sys.path[:0] = [R + "/firmiana-tests", R + "/firmiana-tests/al1"]
import a3b_identity as ai, runtime_cut as rc, splice
al1, head, home, work = sys.argv[1:5]
ps = ai.programs(True)
for d in ("effects3", "e2review", "effects3c", "mtf1"):
    ps += [(d + "/" + os.path.basename(f)[:-4], f) for f in sorted(glob.glob("%s/firmiana-tests/%s/src/*.fmn" % (R, d)))]
ps += [("x/" + os.path.basename(os.path.dirname(os.path.dirname(f))) + "/" + os.path.basename(f)[:-4], os.path.abspath(f)) for f in sys.argv[5:]]
if os.environ.get("ONLY"): ps = [p for p in ps if re.search(os.environ["ONLY"], p[0])]
def raw(elm, src, mode, out):
    proj = ai.project_of(src); w = tempfile.mkdtemp(dir=work)
    try:
        shutil.copytree(proj, w + "/p", ignore=shutil.ignore_patterns("elm-stuff", "*.c", "*.js", "*.o"))
        if os.path.isdir(proj + "/../common/src"): shutil.copytree(proj + "/../common", w + "/common", ignore=shutil.ignore_patterns("elm-stuff"))
        p = subprocess.run([elm, "make", os.path.relpath(src, proj), "--output=" + out, mode], cwd=w + "/p", env=dict(os.environ, ELM_HOME=home), capture_output=True, text=True, timeout=300)
        return open(out, encoding="utf-8").read() if p.returncode == 0 else "ERR " + re.sub(r"\S*%s\S*" % re.escape(w), "", p.stdout + p.stderr)
    finally: shutil.rmtree(w, ignore_errors=True)
def sect(c, defs, o):
    subprocess.run(["gcc", "-std=gnu99", "-O1", "-w", "-ffp-contract=off", "-c", *defs, c, "-o", o], check=True)
    d = subprocess.run(["objdump", "-d", "-r", "-s", "-j", ".text", "-j", ".text.unlikely", "-j", ".rodata", "-j", ".data", o], capture_output=True, text=True).stdout
    return hashlib.sha256(d.split("\n", 3)[3].encode()).hexdigest()
def one(t):
    name, src, mode = t; b = "%s/%s%s" % (work, name.replace("/", "_"), mode)
    x, y = raw(al1, src, mode, b + ".al1.c"), raw(head, src, mode, b + ".head.c")
    if x.startswith("ERR") or y.startswith("ERR"): return name, mode, "both refuse" if x == y else "BAD refuse differs"
    sx, sy = rc.split(x), rc.split(y)
    if sx is None or sy is None: return name, mode, "BAD no marker"
    if sx[1] != sy[1]: return name, mode, "BAD program text"
    mt = re.search(r"^#define FMN_MT 1$", y, re.M) is not None
    if mt: r = "mt whole text equal" if x == y else "BAD mt text"
    else: r = "st runtime = splice" if x == splice.splice(y) else "BAD runtime not splice"
    if not r.startswith("BAD") and not mt and mode == "--rc":
        r += ", objects equal" if sect(b + ".al1.c", ["-DFMN_NO_BITMAP_POOL"], b + ".1.o") == sect(b + ".head.c", [], b + ".2.o") else ", BAD objects"
    for e in (".al1.c", ".head.c", ".1.o", ".2.o"):
        if "BAD" not in r and os.path.exists(b + e): os.remove(b + e)
    return name, mode, r
tot = {}
with cf.ThreadPoolExecutor(2) as ex:
    for n, m, r in ex.map(one, [(n, s, m) for n, s in ps for m in ("--rc", "--no-rc")]):
        print("%-40s %-8s %s" % (n, m, r), flush=True); tot[r] = tot.get(r, 0) + 1
print("TOTAL", tot)
