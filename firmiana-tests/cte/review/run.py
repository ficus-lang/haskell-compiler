#!/usr/bin/env python3
"""run.py -- H22-3 review (docs/notes/H22-3-REVIEW.md): is a value computed at compile time the one that the program computes?

Each program of cases/ is compiled with the evaluator (on), with FIRMIANA_NO_CTE=1 (off) and with FIRMIANA_CTE_VERIFY=1 (verify), counted and
--no-rc, and run; the reference is `off` with gcc -O1. The builds: on gcc -O2, on clang -O2, on gcc ASan+UBSan+FMN_CHECK+FMN_DROP_ALL (counted),
on/off --no-rc with ASan+UBSan, verify, wasm (on), and for a program with threads ThreadSanitizer. Compared: stdout+stderr (the
runtime's own lines apart) and the exit code. A header line `-- EXPECT finding TEXT` marks a program that shows a finding of the review.

  python3 firmiana-tests/cte/review/run.py --elm BIN --elm-home DIR --work DIR [--only R01Sort,...]"""
import argparse, json, os, re, shutil, subprocess, sys, threading, time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import run as cterun  # noqa: E402

BASE = ["-std=c99", "-ffp-contract=off", "-w"]
LIBS = ["-lm", "-lpthread"]
SAN = ["-O1", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL", "-DFMN_CHECK", "-DFMN_DROP_ALL"]
SANX = ["-O1", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined"]
MODES = {"on": {}, "off": {"FIRMIANA_NO_CTE": "1"}, "verify": {"FIRMIANA_CTE_VERIFY": "1"}}


SLOTS = threading.Semaphore(2)     # at most two compiles or programs at a time, whatever the number of threads
TIMES = []


def sh(cmd, cwd, env):
    with SLOTS:
        t = time.time()
        p = subprocess.run(["timeout", "300"] + cmd, cwd=cwd, env=env, capture_output=True)
        TIMES.append((time.time() - t, os.path.basename(cwd) + " " + " ".join(cmd)[-90:]))
    return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")


def clean(text):
    return [ln for ln in text.splitlines() if not ln.startswith(("FMN_STATS", "FMN_DROP_ALL")) and not re.match(r"FMN_CHECK owner: .* faults 0$", ln)]


def one(args, name):
    src = open(os.path.join(args.cases, name + ".fmn")).read()
    d = os.path.join(args.work, name)
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(os.path.join(d, "src"))
    open(os.path.join(d, "src", "Main.fmn"), "w").write(src)
    json.dump(cterun.ELM_JSON, open(os.path.join(d, "elm.json"), "w"))
    env0 = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}
    env0.update(ELM_HOME=args.elm_home, FMN_TIME="1700000000000", TZ="UTC", ASAN_OPTIONS="detect_leaks=0")
    if args.closures:
        env0["FIRMIANA_CTE_CLOSURES"] = "1"
    notes, stats = [], ""

    def make(mode, out, extra=()):
        nonlocal stats
        env = dict(env0, FIRMIANA_CTE_STATS="1", **MODES[mode])
        rc, so, se = sh([args.elm, "make", "src/Main.fmn", "--output=" + out] + list(extra), d, env)
        open(os.path.join(d, out + ".log"), "w").write(so + se)
        if mode == "on" and not extra:
            stats = se
        if rc:
            notes.append("make %s %s: %s" % (mode, " ".join(extra), (so + se)[-900:]))
        return rc == 0

    def run(what, cc, flags, c):
        exe = "x_" + what
        rc, _, se = sh([cc] + BASE + flags + [c, "-o", exe] + LIBS, d, env0)
        if rc:
            notes.append("%s: %s: %s" % (what, cc, se[-700:]))
            return None
        env = dict(env0)
        if mt:                                       # FMN_TIME runs every process on one thread
            env.pop("FMN_TIME")
            env["FMN_WORKERS"] = "4"
        rc, so, se = sh(["./" + exe], d, env)
        open(os.path.join(d, exe + ".out"), "w").write(so + se + "\nexit %d\n" % rc)
        for ln in (so + se).splitlines():
            if ln.startswith("FMN_DROP_ALL:") and not re.search(r" 0 bad, 0 live", ln):
                notes.append("%s: %s" % (what, ln))
        if rc >= 124 or rc < 0 or "AddressSanitizer:DEADLYSIGNAL" in se or "ran out of stack" in se:
            return [ln for ln in clean(so) if ln] + ["crash"]             # a signal or the message of fmn_stack.h: its text depends on the build
        return clean(so + se) + ["exit %d" % rc]

    ok = make("off", "off.c") and make("on", "on.c") and make("verify", "verify.c")
    ref, mt = None, False
    if ok:
        mt = re.search(r"^#define FMN_MT\b", open(os.path.join(d, "on.c")).read(), re.M) is not None
        jobs = [("off", "gcc", ["-O1"], "off.c"), ("on", "gcc", ["-O2"], "on.c"), ("on.clang", "clang", ["-O2"], "on.c"),
                ("on.san", "gcc", SAN, "on.c"), ("verify", "gcc", SANX, "verify.c")]
        if mt:
            jobs += [("on.tsan", "gcc", ["-O1", "-g", "-fsanitize=thread"], "on.c"),
                     ("on.stick", "gcc", ["-O1", "-DFMN_MT_STICK_EARLY", "-DFMN_DROP_ALL"], "on.c")]
        elif make("off", "offn.c", ["--no-rc"]) and make("on", "onn.c", ["--no-rc"]):
            jobs += [("off.norc", "gcc", SANX, "offn.c"), ("on.norc", "gcc", SANX, "onn.c")]
        if args.quick:
            jobs = [j for j in jobs if j[0] in ("off", "on", "on.san", "on.norc", "on.tsan")]
        with ThreadPoolExecutor(max_workers=len(jobs)) as ex:
            outs = list(ex.map(lambda j: run(*j), jobs))
        ref = outs[0]
        for (what, _, _, _), out in zip(jobs[1:], outs[1:]):
            if out is not None and out != ref:
                notes.append("%s differs from off: %s" % (what, diff(ref, out)))
        if not mt and not args.quick and os.environ.get("WASI_SDK_PATH") and make("on", "on.wasm", ["--target=wasm"]):
            rc, so, se = sh(["wasmtime", "run", "on.wasm"], d, env0)
            out = [ln for ln in clean(so) if ln] + ["crash"] if rc >= 124 or rc < 0 or "call stack exhausted" in se else clean(so + se) + ["exit %d" % rc]
            open(os.path.join(d, "x_wasm.out"), "w").write("\n".join(out))
            if out != ref:
                notes.append("wasm differs from off: " + diff(ref, out))
    res = len(re.findall(r"^FIRMIANA_CTE_STATS: residual ", stats, re.M))
    kept = re.findall(r"^FIRMIANA_CTE_STATS: (?:kept|stuck) author/project:Main\.(.*)$", stats, re.M)
    return name, res, kept, notes, len(ref or []), re.findall(r"^-- EXPECT finding (.*)$", src, re.M)


def diff(a, b):
    n = sum(1 for x, y in zip(a, b) if x != y) + abs(len(a) - len(b))
    for i, (x, y) in enumerate(zip(a, b)):
        if x != y:
            k = next((j for j, (p, q) in enumerate(zip(x, y)) if p != q), min(len(x), len(y)))
            k0 = max(0, k - 60)
            return "%d lines; line %d col %d:\n      off %s\n      got %s" % (n, i + 1, k, (x[:30] + " .. " + x[k0:k + 80]), (y[:30] + " .. " + y[k0:k + 80]))
    return "%d lines / %d lines; more: %r" % (len(a), len(b), (a[len(b):] or b[len(a):])[:4])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", required=True)
    ap.add_argument("--work", required=True)
    ap.add_argument("--only", default="")
    ap.add_argument("-j", type=int, default=2, help="compiles and programs at a time (at most 2)")
    ap.add_argument("--closures", action="store_true", help="FIRMIANA_CTE_CLOSURES=1: values that hold functions too")
    ap.add_argument("--cases", default=os.path.join(HERE, "cases"))
    ap.add_argument("--quick", action="store_true", help="off and on with gcc, on with the sanitizers, on --no-rc")
    ap.add_argument("-v", action="store_true")
    args = ap.parse_args()
    global SLOTS
    SLOTS = threading.Semaphore(max(1, min(args.j, 2)))
    names = sorted(f[:-4] for f in os.listdir(args.cases) if f.endswith(".fmn"))
    if args.only:
        names = [n for n in names if n in args.only.split(",")]
    bad = 0
    with ThreadPoolExecutor(max_workers=4) as ex:
        for name, res, kept, notes, lines, expect in ex.map(lambda n: one(args, n), names):
            print("%-14s residuals %d, output lines %d, %s" % (name, res, lines, "DIFFERS" if notes else "equal"), *["[expected: %s]" % e for e in expect])
            if args.v:
                for k in kept:
                    print("    not used: " + k[:200])
            for n in notes:
                print("  " + n)
            bad += 1 if bool(notes) != bool(expect) else 0
    if args.v:
        for t, what in sorted(TIMES, reverse=True)[:4]:
            print("    %.1f s  %s" % (t, what))
    print("cte-review: %d programs, %d not as expected" % (len(names), bad))
    sys.exit(1 if bad else 0)


main()
