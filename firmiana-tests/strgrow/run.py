#!/usr/bin/env python3
"""STR-4 (Firmiana.Mono.Rc.StrGrow, runtime/fmn_strgrow.h; docs/notes/STR-4.md): `++` on Strings consumes the operands that die in it, and a long
string with one owner grows in place.

  python3 firmiana-tests/strgrow/run.py --elm bin/elmficNN --elm-home H [--no-wasm] [--no-wine]

  output   Grow.fmn = expected/strgrow.out (Elm 0.19.3, see firmiana-tests/goldens.py): gcc and clang -O2 (0 live), FMN_DROP_ALL (0 bad, 0 live), ASan
           and UBSan without the pool, --no-rc, FIRMIANA_NO_STRGROW=1, the MT runtime (also with ASan), WASM, and Windows (llvm-mingw, wine)
  growth   Turns.fmn: for each shape of LINEAR, 200,000 steps may cost at most LIMIT times the instructions of 100,000 (perf stat, user mode;
           without perf the least time of three runs, with 20 ms more). gcc -O2; for the shapes of WASM also WASM, by time
  off      with the switch `append` and `prepend` are quadratic again: the rule is what makes them linear; the same for the folds, concat and join
           with the switch of slice 3 alone (FIRMIANA_NO_STRGROW_PARAMS=1), which leaves `append` linear; and for tuples, triples and records with that of slice 4
           (FIRMIANA_NO_STRGROW_PARTS=1), which leaves `foldApp` linear
  faults   faults.sh: the tests of the runtime find each fault put into fmn_strgrow.h
The faults of the pass (FIRMIANA_RC_MUTATE=bN and eN) are tested by firmiana-tests/rccheck_faults.py, the ThreadSanitizer test by runtime/test.sh.
"""
import argparse, os, re, shutil, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
WARN = ["-std=c99", "-pedantic", "-Wall", "-Wextra", "-Wno-unused-function", "-ffp-contract=off"]
SAN = ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL", "-Wno-maybe-uninitialized"]
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "--"]
SDK = os.environ.get("WASI_SDK_PATH") or "/opt/wasi-sdk"
MINGW = os.environ.get("LLVM_MINGW") or next((os.path.realpath(p) for p in [os.path.join(HERE, "..", "..", "..", "tools", "llvm-mingw-20261202")] if os.path.isdir(p)), "")     # realpath: Level 1 reaches the checkout through a link
LINEAR = ["append", "prepend", "both", "rec", "rec2", "double", "viewR", "viewL", "keep", "readEnd", "index",
          "foldApp", "foldPre", "foldR", "foldIf", "foldName", "concatF", "concatLast", "joinF", "joinMid",       # this line: slice 3 (Firmiana.Mono.BorrowGrow); the next ones: slice 4, foldTuple and Pairs.fmn
          "foldTuple", "tupCase", "tupLet", "tupIf", "tupName", "tupEta", "tupParts", "tupMap", "tupMix", "tupConcat", "tupJoin", "tupTwo",
          "triple", "tripleName", "recLit", "recPat", "recName", "loopStep", "loopParts", "loopCase"]
# not linear: dict, cons, lenAfter, first, inner; owners and kept by design
ONWASM = ["append", "prepend", "both", "rec2", "foldApp", "concatF", "joinMid", "foldTuple", "triple", "loopStep"]
SLICE3 = ["foldApp", "concatF", "joinF"]
SLICE4 = ["foldTuple", "tupMap", "triple", "recLit", "loopStep"]
N, LIMIT = 100000, 2.3


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--no-wasm", action="store_true"); ap.add_argument("--no-wine", action="store_true")
    a = ap.parse_args()
    elm = os.path.abspath(a.elm); ok = []; bad = []
    tmp = tempfile.mkdtemp(dir=os.environ.get("TMPDIR"), prefix="strgrow-")
    pool = ThreadPoolExecutor(2)
    wasm = not a.no_wasm; wine = not a.no_wine and bool(MINGW) and bool(shutil.which("wine"))

    def say(good, what, detail=""):
        (ok if good else bad).append(what)
        if not good: print("FAIL %s %s" % (what, detail))

    d = os.path.join(tmp, "p"); shutil.copytree(HERE, d, ignore=shutil.ignore_patterns("elm-stuff", "run.py")); shutil.copy(os.path.join(d, "growth", "Turns.fmn"), os.path.join(d, "src"))

    def make(mod, out, *flags, **more):
        p = subprocess.run([elm, "make", "src/%s.fmn" % mod, "--output=" + out, *flags], cwd=d, env=dict(os.environ, ELM_HOME=a.elm_home, **more), capture_output=True, text=True, timeout=300)
        say(p.returncode == 0, "compile " + out, (p.stdout + p.stderr)[-600:])

    def build(job):       # WASM: the stack is as large as terminal/src/Wasm.hs makes it (the default of 64 KB is too small for a foldr over 1,001 tuples)
        cc, flags, c, exe = job
        cmd = {"wasm": [os.path.join(SDK, "bin", "clang"), "-w", "-ffp-contract=off", "-Wl,--stack-first", "-Wl,-z,stack-size=8388608"], "wine": [os.path.join(MINGW, "bin", "x86_64-w64-mingw32-clang"), "-w", "-ffp-contract=off"]}.get(cc, [cc, *WARN])
        b = subprocess.run([*cmd, *flags, c, "-o", exe] + ([] if cc == "wasm" else ["-lm", "-lpthread"]), cwd=d, capture_output=True, text=True)
        return None if b.returncode == 0 and not b.stderr else b.stderr[-400:] or "exit %d" % b.returncode

    def command(cc, exe): return ["wasmtime", "run", exe] if cc == "wasm" else ["wine", exe] if cc == "wine" else [*CAP, os.path.join(d, exe)]

    def run(cc, exe, *args):
        r = subprocess.run(command(cc, exe) + list(args), cwd=d, capture_output=True, timeout=120, env=dict(os.environ, WINEDEBUG="-all", ASAN_OPTIONS="detect_leaks=%d" % (exe not in noleak)))
        out, err = (x.decode("utf-8", "replace").replace("\r\n", "\n") for x in (r.stdout, r.stderr))
        return (out, err) if r.returncode == 0 else (None, "exit %d %s" % (r.returncode, err[-400:]))

    noleak = set()       # MT: the drop list of a worker thread is lost when the process ends (also without STR-4)
    perf = bool(shutil.which("perf")) and subprocess.run(["perf", "stat", "-x,", "-e", "instructions:u", "true"], capture_output=True, text=True).stderr.split(",")[0].isdigit()

    def cost(cc, exe, shape, n):       # (what it printed, instructions, or ms)
        if perf and cc == "gcc":
            r = subprocess.run([*CAP, "perf", "stat", "-x,", "-e", "instructions:u", os.path.join(d, exe), shape, str(n)], cwd=d, capture_output=True, text=True, timeout=120)
            m = re.search(r"^(\d+),[^,]*,instructions", r.stderr, re.M)
            return (r.stdout, int(m[1])) if r.returncode == 0 and m else (None, 0)
        best = None
        for _ in range(3):
            t = time.monotonic(); out, _ = run(cc, exe, shape, str(n)); t = (time.monotonic() - t) * 1000
            if out is None: return None, 0
            best = t if best is None else min(best, t)
        return out, best

    def ratio(cc, exe, shape):       # (is it linear, the two costs)
        (o0, _), (o1, one), (o2, two) = cost(cc, exe, shape, 1), cost(cc, exe, shape, N), cost(cc, exe, shape, 2 * N)
        slack = 0 if perf and cc == "gcc" else 20
        return None not in (o0, o1, o2) and two <= LIMIT * one + slack, one, two

    try:
        make("Grow", "on.c", "--rc"); make("Grow", "norc.c", "--no-rc"); make("Grow", "off.c", "--rc", FIRMIANA_NO_STRGROW="1"); make("Grow", "mt.c", "--rc", FIRMIANA_MT="1")
        make("Turns", "turns.c", "--rc"); make("Turns", "turnsoff.c", "--rc", FIRMIANA_NO_STRGROW="1")
        make("Grow", "off3.c", "--rc", FIRMIANA_NO_STRGROW_PARAMS="1"); make("Turns", "turnsoff3.c", "--rc", FIRMIANA_NO_STRGROW_PARAMS="1")
        make("Grow", "off4.c", "--rc", FIRMIANA_NO_STRGROW_PARTS="1"); make("Turns", "turnsoff4.c", "--rc", FIRMIANA_NO_STRGROW_PARTS="1")
        text = {c: open(os.path.join(d, c)).read() if os.path.exists(os.path.join(d, c)) else "" for c in ("on.c", "off.c", "off3.c")}
        say(all(re.search(r"\bfmn_str_append_%s\(" % k, text["on.c"]) for k in ("l", "r", "lr")), "the three kernels are in on.c")
        say("fmn_us_join_r(" in text["on.c"] and "fmn_us_join_r(" not in text["off3.c"], "join_r is in on.c, not in off3.c")
        say("fmn_str_append_" not in text["off.c"] and "fmn_us_join_r(" not in text["off.c"], "no kernel, no runtime with the switch")
        O2, DROP = ["-O2", "-DFMN_STATS"], ["-O1", "-DFMN_DROP_ALL", "-DFMN_STATS"]
        free = r"FMN_DROP_ALL: \d+ objects checked, 0 bad, 0 live after the free"
        outs = [("gcc", O2, "on.c", r" live 0 "), ("clang", O2, "on.c", r" live 0 "), ("gcc", SAN, "on.c", None), ("gcc", DROP, "on.c", free), ("gcc", ["-O1"], "norc.c", None),
                ("gcc", O2, "off.c", r" live 0 "), ("gcc", O2, "off3.c", r" live 0 "), ("gcc", O2, "off4.c", r" live 0 "), ("gcc", ["-O2"], "mt.c", None), ("gcc", SAN + ["-D_POSIX_C_SOURCE=200809L"], "mt.c", None)]
        if wasm: outs.append(("wasm", O2, "on.c", r" live 0 "))
        if wine: outs.append(("wine", ["-O2"], "on.c", None))
        grow = [("gcc", ["-O2"], "turns.c"), ("gcc", ["-O2"], "turnsoff.c"), ("gcc", ["-O2"], "turnsoff3.c"), ("gcc", ["-O2"], "turnsoff4.c")] + ([("wasm", ["-O2"], "turns.c")] if wasm else [])
        jobs = [(cc, fl, c, "x%d%s" % (k, ".exe" if cc == "wine" else "")) for k, (cc, fl, c) in enumerate([o[:3] for o in outs] + grow)]
        noleak.update(j[3] for j in jobs if j[2] == "mt.c")
        errs = list(pool.map(build, jobs))
        want = open(os.path.join(HERE, "..", "expected", "strgrow.out"), encoding="utf-8").read()
        for (cc, fl, c, exe), err, (_, _, _, line) in zip(jobs, errs, outs):
            out, said = run(cc, exe) if err is None else (None, err)
            say(out == want and (line is None or re.search(line, said)), "output %s %s %s" % (c, cc, " ".join(fl[:2])), said[-300:] if out is None else "differs" if out != want else said[-300:])

        worst = 0.0
        for (cc, fl, c, exe), err in list(zip(jobs, errs))[len(outs):]:
            if err: say(False, "growth %s %s" % (c, cc), err); continue
            if c in ("turnsoff3.c", "turnsoff4.c"):
                still = "append" if c == "turnsoff3.c" else "foldApp"
                good, one, two = ratio(cc, exe, still)
                say(good, "%s: %s stays linear" % (c, still), "%.4g %.4g" % (one, two))
            if c != "turns.c":
                for s in ("append", "prepend") if c == "turnsoff.c" else SLICE3 if c == "turnsoff3.c" else SLICE4:
                    one, two = cost(cc, exe, s, 20000)[1], cost(cc, exe, s, 40000)[1]
                    # the copies are memcpy's: a quarter of an instruction for each byte or less, so the total grows by less than four times
                    say(two > 2.6 * one, "%s: %s is quadratic with the switch" % (c, s), "%.4g %.4g" % (one, two))
                continue
            for s in LINEAR if cc == "gcc" else ONWASM:
                good, one, two = ratio(cc, exe, s)
                if not good: good, one, two = ratio(cc, exe, s)       # once more: a time may be disturbed
                if cc == "gcc": worst = max(worst, two / max(one, 1))
                say(good, "growth %s %s" % (cc, s), "%d steps %.4g, %d steps %.4g (%s)" % (N, one, 2 * N, two, "instructions" if perf and cc == "gcc" else "ms"))

        f = subprocess.run(["bash", os.path.join(HERE, "faults.sh")], env=dict(os.environ, S=tmp), capture_output=True, text=True, timeout=300)
        lines = f.stdout.splitlines()
        for x in lines: say(x.startswith("ok "), "faults " + x[3:])
        say(len(lines) == 13, "faults.sh", f.stderr[-300:] or "%d lines" % len(lines))

        checks = 89 + (11 if wasm else 0) + (1 if wine else 0)      # 10 compiles, 3 texts, 10 outputs, 40 shapes, 12 off, 14 faults; + WASM: 1 output, 10 shapes; + wine
        if len(ok) + len(bad) != checks: say(False, "checks", "%d run, %d expected" % (len(ok) + len(bad), checks))
        print("strgrow: %d ok, %d failures; %d shapes linear, the worst %.2f times for twice the steps (%s); wine %s" % (len(ok), len(bad), len(LINEAR), worst, "instructions" if perf else "ms", "yes" if wine else "no"))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
