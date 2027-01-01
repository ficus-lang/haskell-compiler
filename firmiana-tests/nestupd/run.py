#!/usr/bin/env python3
"""NEST-1 (Firmiana.Mono.NestRead; docs/notes/NEST-1.md): the update of a record inside a record copies no vector.

  python3 firmiana-tests/nestupd/run.py --elm bin/elmficNN --elm-home H [--no-wasm]

  output     Nestupd.fmn = expected/nestupd.out (Elm 0.19.3 with vecshim): gcc and clang -O2 (0 live), FMN_DROP_ALL (0 bad, 0 live), ASan and
             UBSan without the pool, --no-rc, with both switches (FIRMIANA_NO_NESTREAD=1, FIRMIANA_NO_LETREAD=1), and WASM
  copies     Copies.fmn: for every function of Shapes.fmn the vectors copied by 1,000 and by 2,000 updates (FMN_STATS): the `y...` a few,
             while the vectors grow; the `n...` one for each update. In the builds gcc -O2, ASan+UBSan, FMN_DROP_ALL and WASM
  captured   Captured.elm (FIX-PVSCOPE: the update of every field is the only use of a captured record) = expected/captured.out (elm0193):
             gcc -O2 (0 live), ASan and UBSan, FMN_DROP_ALL, WASM, and JavaScript with node
  off        with the switches the shapes of OFF1 (rule 1) and OFF2 (rule 2) copy at each update again: the rule is what keeps them linear
The faults (FIRMIANA_RC_MUTATE=oN, qN) are tested by firmiana-tests/rccheck_faults.py.
"""
import argparse, os, re, shutil, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
os.environ["FMN_STRICT_CHECKS"] = "1"      # CHECK-FALLBACK: a program that a checker refuses is an error

HERE = os.path.dirname(os.path.abspath(__file__))
WARN = ["-std=c99", "-pedantic", "-Wall", "-Wextra", "-Wno-unused-function", "-ffp-contract=off"]
SAN = ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL", "-Wno-maybe-uninitialized"]
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "--"]
OFF1 = ["yOne", "yBoth", "yAll", "yTwo", "yBranch", "yLength", "yCall", "yHof", "yDeep", "yVecOuter"]
OFF2 = ["yLet", "yLetTurns", "yPair", "yCase", "yOnly", "yLetLength", "yVecOnly", "yVecOuterLet"]
SDK = os.environ.get("WASI_SDK_PATH") or "/opt/wasi-sdk"


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--no-wasm", action="store_true")
    a = ap.parse_args()
    elm = os.path.abspath(a.elm); ok = []; bad = []
    tmp = tempfile.mkdtemp(dir=os.environ.get("TMPDIR"), prefix="nestupd-")
    pool = ThreadPoolExecutor(2)
    wasm = not a.no_wasm

    def say(good, what, detail=""):
        (ok if good else bad).append(what)
        if not good: print("FAIL %s %s" % (what, detail))

    d = os.path.join(tmp, "p"); shutil.copytree(HERE, d, ignore=shutil.ignore_patterns("elm-stuff", "run.py")); shutil.copy(os.path.join(d, "copies", "Copies.fmn"), os.path.join(d, "src"))
    shutil.copy(os.path.join(d, "captured", "Captured.elm"), os.path.join(d, "src"))

    def make(mod, out, *flags, ext="fmn", **more):
        env = dict(os.environ, ELM_HOME=a.elm_home, **more)
        p = subprocess.run([elm, "make", "src/%s.%s" % (mod, ext), "--output=" + out, *flags], cwd=d, env=env, capture_output=True, text=True, timeout=300)
        say(p.returncode == 0, "compile " + out, (p.stdout + p.stderr)[-600:])

    def build(job):
        cc, flags, c, exe = job
        if cc == "wasm":
            b = subprocess.run([os.path.join(SDK, "bin", "clang"), "-w", "-ffp-contract=off", *flags, c, "-o", exe], cwd=d, capture_output=True, text=True)
        else:
            b = subprocess.run([cc, *WARN, *flags, c, "-o", exe, "-lm", "-lpthread"], cwd=d, capture_output=True, text=True)
        return None if b.returncode == 0 and not b.stderr else b.stderr[-400:] or "exit %d" % b.returncode

    def run(cc, exe, *args):
        r = subprocess.run((["wasmtime", "run", exe] if cc == "wasm" else [*CAP, os.path.join(d, exe)]) + list(args), cwd=d, capture_output=True, text=True, timeout=120)
        return (r.stdout, r.stderr) if r.returncode == 0 else (None, "exit %d %s" % (r.returncode, r.stderr[-400:]))

    try:
        off = {"FIRMIANA_NO_NESTREAD": "1", "FIRMIANA_NO_LETREAD": "1"}
        make("Nestupd", "on.c", "--rc"); make("Nestupd", "norc.c", "--no-rc"); make("Nestupd", "off.c", "--rc", **off)
        make("Copies", "con.c", "--rc"); make("Copies", "coff1.c", "--rc", FIRMIANA_NO_NESTREAD="1"); make("Copies", "coff2.c", "--rc", FIRMIANA_NO_LETREAD="1")
        make("Captured", "cap.c", "--rc", ext="elm"); make("Captured", "cap.js", ext="elm")
        O2, DROP = ["-O2", "-DFMN_STATS"], ["-O1", "-DFMN_DROP_ALL", "-DFMN_STATS"]
        free = r"FMN_DROP_ALL: \d+ objects checked, 0 bad, 0 live after the free"
        outs = [("gcc", O2, "on.c", r" live 0 "), ("clang", O2, "on.c", r" live 0 "), ("gcc", SAN, "on.c", None), ("gcc", DROP, "on.c", free),
                ("gcc", ["-O1"], "norc.c", None), ("gcc", O2, "off.c", r" live 0 ")] + ([("wasm", O2, "on.c", r" live 0 ")] if wasm else [])
        copies = [("gcc", O2, "con.c"), ("gcc", SAN + ["-DFMN_STATS"], "con.c"), ("gcc", DROP, "con.c")] + ([("wasm", O2, "con.c")] if wasm else [])
        offs = [("gcc", O2, "coff1.c"), ("gcc", O2, "coff2.c")]
        caps = [("gcc", O2, "cap.c", r" live 0 "), ("gcc", SAN, "cap.c", None), ("gcc", DROP, "cap.c", free)] + ([("wasm", O2, "cap.c", r" live 0 ")] if wasm else [])
        jobs = [(cc, fl, c, "x%d" % k) for k, (cc, fl, c) in enumerate([o[:3] for o in outs] + copies + offs + [o[:3] for o in caps])]
        errs = list(pool.map(build, jobs))
        want, want_caps = (open(os.path.join(HERE, "..", "expected", f), encoding="utf-8").read() for f in ("nestupd.out", "captured.out"))
        name = lambda j: "%s %s %s" % (j[2], j[0], " ".join(j[1][:2]))
        def outputs(results, kinds, text0):
            for ((cc, fl, c, exe), err), (_, _, _, line) in zip(results, kinds):
                out, text = run(cc, exe) if err is None else (None, err)
                say(out == text0 and (line is None or re.search(line, text)), "output " + name((cc, fl, c)), text[-300:] if out is None else "differs" if out != text0 else text[-300:])

        results = list(zip(jobs, errs))
        outputs(results, outs, want)
        outputs(results[-len(caps):], caps, want_caps)
        r = subprocess.run(["node", "-e", 'require("./cap.js").Elm.Captured.init()'], cwd=d, capture_output=True, text=True, timeout=60)
        say(r.stdout == want_caps, "output cap.js node", r.stderr[-300:] or "differs")

        shapes = re.findall(r'^        "([yn][A-Za-z]+)" ->$', open(os.path.join(HERE, "copies", "Copies.fmn")).read(), re.M)
        inside = set(re.findall(r"^([yn][A-Z]\w+) :", open(os.path.join(HERE, "src", "Shapes.fmn")).read(), re.M)) - {"yLog", "yLetLog", "nRebound"}      # these print, or have a second record
        say(set(shapes) == inside, "shapes", "not in both: %s" % sorted(set(shapes) ^ inside))

        def counted(job, names):       # name: (the output of 2,000, copies of 1,000, of 2,000)
            def one(s):
                n = []
                for k in ("1000", "2000"):
                    out, text = run(job[0], job[3], s, k); m = re.search(r"^FMN_STATS: .* copied (\d+)", text, re.M)
                    n.append(int(m[1]) if out is not None and m else -1)
                return s, (out, *n)
            return dict(pool.map(one, names))

        first = None
        k0 = len(outs)
        for job, err in list(zip(jobs, errs))[k0:k0 + len(copies)]:
            if err: say(False, "copies " + name(job), err); continue
            got = counted(job, shapes)
            wrong = ["%s %s" % (s, v[1:]) for s, v in got.items() if not ((0 <= v[1] < 40 and 0 <= v[2] < v[1] + 5) if s[0] == "y" else (v[1] >= 990 and v[2] >= 1990))]
            say(not wrong, "copies " + name(job), "; ".join(wrong))
            if first is None: first = got
            else: say({s: v[0] for s, v in got.items()} == {s: v[0] for s, v in first.items()}, "copies: values " + name(job))
        for job, err, names, rule in zip(jobs[k0 + len(copies):], errs[k0 + len(copies):], (OFF1, OFF2), (1, 2)):
            got = counted(job, names) if err is None else {}
            wrong = ["%s %s" % (s, v[1:]) for s, v in got.items() if v[2] < 1990 or first is None or v[0] != first[s][0]]
            say(got and not wrong, "off: rule %d" % rule, err or "; ".join(wrong))

        checks = 30 if wasm else 26      # 8 compiles, 12 outputs, the shapes, 4 copies, 3 values, 2 off
        if len(ok) + len(bad) < checks: say(False, "checks", "%d run, at least %d expected" % (len(ok) + len(bad), checks))
        most = max(v[2] for s, v in first.items() if s[0] == "y") if first else -1
        print("nestupd: %d ok, %d failures; %d shapes, at most %d copies in 2,000 updates, %d must copy" % (len(ok), len(bad), len([s for s in shapes if s[0] == "y"]), most, len([s for s in shapes if s[0] == "n"])))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
