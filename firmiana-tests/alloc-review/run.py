#!/usr/bin/env python3
"""REV-3 (docs/notes/ALLOC-REVIEW.md): random programs against the pool, rnd.c. No Firmiana compiler is needed.

  python3 firmiana-tests/alloc-review/run.py [--minutes 5] [--only NAME,..] [--mutants] [--jobs 2] [--seed 1]

Makes a copy of the runtime whose FMN_DROP_ALL registry calls rnd.c's shadow table, builds it in the flavours below and runs each with new seeds
until its share of the time is used. --mutants: runtimes broken on purpose must fail."""
import argparse, concurrent.futures as cf, os, re, shutil, subprocess, sys, tempfile, time
HERE = os.path.dirname(os.path.abspath(__file__)); RT = os.path.join(HERE, "..", "..", "runtime")
SMALL = "-DFMN_BULK_N=16 -DFMN_LOOK_WALKS=5 -DFMN_LOOK_SLABS=1 -DFMN_LOOK_CELLS=16 -DFMN_WALK_LOOK=8u -DFMN_WALK_RUN=2 -DFMN_WALK_PLAIN=3".split()
MID = "-DFMN_BULK_N=300 -DFMN_LOOK_WALKS=200 -DFMN_LOOK_SLABS=1 -DFMN_LOOK_CELLS=300 -DFMN_WALK_LOOK=64u".split()
ASAN = "-O1 -g -fsanitize=address,undefined -fno-sanitize-recover=undefined".split()
TSAN = "-O1 -g -fsanitize=thread".split()
MT = ["-DFMN_MT", "-pthread"]
# name: compiler, flags, arguments after the seed
F = {}
for cc in ("gcc", "clang"):
    a = ASAN + (["-fuse-ld=bfd"] if cc == "clang" else [])
    F["st-small-" + cc] = (cc, ["-O2", "-DFMN_CHECK"] + SMALL, ["1500"])
    F["st-default-" + cc] = (cc, ["-O2"], ["12000"])
    F["st-asan-" + cc] = (cc, a + SMALL, ["400"])
    F["mt4-small-" + cc] = (cc, ["-O2"] + MT + SMALL, ["500", "4", "4"])
    F["mt16-mid-" + cc] = (cc, ["-O2"] + MT + MID, ["400", "16", "3"])
    F["mt8-check-" + cc] = (cc, ["-O2", "-DFMN_CHECK"] + MT + SMALL, ["150", "8", "2"])
    F["mt8-asan-" + cc] = (cc, a + MT + SMALL, ["150", "8", "3"])
F["mt1-small-gcc"] = ("gcc", ["-O2"] + MT + SMALL, ["1500", "1", "2"])
F["mt16-default-gcc"] = ("gcc", ["-O2"] + MT, ["1500", "16", "2"])
F["mt4-tsan-gcc"] = ("gcc", TSAN + MT + SMALL, ["100", "4", "3"])
F["mt16-tsan-gcc"] = ("gcc", TSAN + MT + MID, ["60", "16", "2"])
WASI = "/opt/wasi-sdk/bin/clang"                                    # wasm32: one thread; the MT runtime too
for m, x in (("st", []), ("mt1", ["-DFMN_MT"])): F["wasm-%s-small" % m] = (WASI, ["--target=wasm32-wasip1", "-O2", "-Wl,-z,stack-size=1048576"] + x + SMALL, ["500"])
# file, text, replacement, flavour that must see it
MUTANTS = {
    "bulk-no-owner-test": ("fmn_mt_bulk.h", " && FMN_SLAB_OF(o)->owner == self) fmn_pool_mark", ") fmn_pool_mark", "mt4-small-gcc"),
    # not here: the owner test of fmn_pool_look. A foreign cell on a class list is of a thread that ended, so its mark races with nobody (test_pool_look.c has it)
    "look-keeps-the-list": ("fmn_pool.h", "fmn_free_list[c] = NULL; found = 1;", "found = 1;", "st-small-gcc"),
    "look-loses-the-rest": ("fmn_mt_look.h", "*kept = p; found = 1;", "*kept = NULL; found = 1;", "mt4-small-gcc"),
    "take-leaves-a-bit": ("fmn_pool.h", "      s->bits[w] = b;\n", "      if (k != 0) s->bits[w] = b;\n", "st-small-gcc"),
    "take-low-too-far": ("fmn_pool.h", "else g->low = w;", "else g->low = w + 1;", "st-small-gcc"),
    "drain-loses-the-rest": ("fmn_mt_pool.h", "if (left == 0) { fmn_pool_mark(r, k); r = nx; continue; }", "if (left == 0) break;", "mt4-small-gcc"),
    "crossed-not-tested": ("fmn_mt_free.h", "if (fmn_heap_self == NULL || FMN_SLAB_OF(o)->owner != fmn_heap_self) { fmn_free_remote(o); return; }", "", "mt4-small-gcc"),
    "push-relaxed": ("fmn_mt_pool.h", "&top, o, 1, __ATOMIC_RELEASE", "&top, o, 1, __ATOMIC_RELAXED", "mt4-tsan-gcc"),
}

def runtime_copy(d, edit=None):
    os.makedirs(d)
    for f in os.listdir(RT):
        if f.endswith(".h"): shutil.copy(os.path.join(RT, f), d)
    def sub(f, a, b):
        p = os.path.join(d, f); t = open(p).read()
        if t.count(a) != 1: raise SystemExit("run.py: %s: %r found %d times" % (f, a, t.count(a)))
        open(p, "w").write(t.replace(a, b))
    for f, g in (("add", "born"), ("del", "dead")):
        sub("fmn_rt.h", "static void fmn_reg_%s(void *o) {" % f, "static void shadow_%s(void *o);\nstatic void fmn_reg_%s(void *o) { shadow_%s(o); if (o != NULL) return;" % (g, f, g))
    open(os.path.join(d, "fmn_mt_dropall.h"), "w").write("/* no lock: rnd.c */\n")
    if edit: sub(*edit)

def build(tmp, rt, name):
    cc, flags, _ = F[name]; exe = os.path.join(tmp, os.path.basename(rt) + "-" + name)
    r = subprocess.run([cc, "-std=gnu99", "-w", "-ffp-contract=off", *flags, "-I", rt, "-I", RT, os.path.join(HERE, "rnd.c"), "-o", exe, "-lm"], capture_output=True, text=True)
    if r.returncode != 0: raise SystemExit("build %s: %s" % (name, r.stderr[-2000:]))
    return exe

def once(exe, name, seed):
    env = dict(os.environ, TSAN_OPTIONS="halt_on_error=1 exitcode=66", ASAN_OPTIONS="detect_leaks=1")
    cmd = [exe, str(seed)] + F[name][2]
    if name.startswith("wasm"): cmd = ["wasmtime"] + cmd
    if "tsan" in name: cmd = ["setarch", "-R"] + cmd
    try: r = subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=120, env=env)
    except subprocess.TimeoutExpired: return False, "timeout"
    return r.returncode == 0 and r.stdout.startswith("ok"), (r.stdout.strip() if r.returncode == 0 else "exit %d: %s" % (r.returncode, r.stderr.strip()[:1500]))

def main():
    p = argparse.ArgumentParser(); p.add_argument("--minutes", type=float, default=5); p.add_argument("--only"); p.add_argument("--mutants", action="store_true"); p.add_argument("--seed", type=int, default=1); p.add_argument("--jobs", type=int, default=2)
    a = p.parse_args(); bad = 0
    tmp = tempfile.mkdtemp(prefix="allocrev-", dir=os.environ.get("TMPDIR"))
    try:
        if a.mutants:
            for m, (f, x, y, fl) in MUTANTS.items():
                if a.only and m not in a.only.split(","): continue
                rt = os.path.join(tmp, m); runtime_copy(rt, (f, x, y)); exe = build(tmp, rt, fl)
                for s in range(1, 9):
                    ok, why = once(exe, fl, s)
                    if not ok: break
                print("%s mutant %s (%s, seed %d): %s" % ("ok  " if not ok else "FAIL", m, fl, s, why.splitlines()[0][:150] if not ok else "NOT FOUND")); bad |= ok
            return bad
        rt = os.path.join(tmp, "rt"); runtime_copy(rt)
        names = a.only.split(",") if a.only else list(F)
        with cf.ThreadPoolExecutor(a.jobs) as ex:
            exes = dict(zip(names, ex.map(lambda n: build(tmp, rt, n), names)))
            def share(n):
                end = time.time() + a.minutes * 60 * a.jobs / len(names); s = a.seed; last = ""
                while True:
                    ok, why = once(exes[n], n, s)
                    if not ok: return "FAIL %s seed %d: %s" % (n, s, why)
                    last = why; s += 1
                    if time.time() >= end: return "ok   %-18s %4d seeds; the last: %s" % (n, s - a.seed, last[3:])
            for r in ex.map(share, names): print(r, flush=True); bad |= r.startswith("FAIL")
    finally: shutil.rmtree(tmp, ignore_errors=True)
    return bad
if __name__ == "__main__": sys.exit(main())
