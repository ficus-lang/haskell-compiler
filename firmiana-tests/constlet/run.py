#!/usr/bin/env python3
"""INLINE-1 (Firmiana.Mono.Rc.ConstLet, Firmiana.Mono.CGen.MapInline; docs/notes/INLINE-1.md): a variable that only names a top level
value has no count, and the functions given to String.map are written `static inline`.

  python3 firmiana-tests/constlet/run.py --elm bin/elmficNN --elm-home H [--no-wasm]

  output     Constlet.fmn = expected/constlet.out (Elm 0.19.3 with vecshim): gcc and clang -O2 (0 live), -DFMN_CHECK, FMN_DROP_ALL (0 bad, 0 live),
             ASan and UBSan without the pool, --no-rc, both switches off, as an MT program (FIRMIANA_MT=1), divided into files, and WASM
  text       with the rule the functions of READ count nothing; without it (FIRMIANA_NO_CONSTLET=1) each does. The functions of INLINE are
             `static inline`, without it (FIRMIANA_NO_MAPINLINE=1) none is
  off        with both switches the program runs more dups: the rule is what saves them
"""
import argparse, os, re, shutil, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
WARN = ["-std=c99", "-pedantic", "-Wall", "-Wextra", "-Wno-unused-function", "-ffp-contract=off"]
SAN = ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL", "-Wno-maybe-uninitialized"]
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "--"] if shutil.which("systemd-run") and os.environ.get("XDG_RUNTIME_DIR") else []
SDK = os.environ.get("WASI_SDK_PATH") or "/opt/wasi-sdk"
QUIET = {"mt.c": ["-w", "-D_POSIX_C_SOURCE=200809L"], "norc.c": ["-Wno-unused-variable"]}       # funlockfile with -std=c99; a `let` whose uses LiftConst took away
READ = ["lookUp", "readLoop"]
INLINE = ["lookUp", "big", "steps", "logged"]


def function(c, name):
    """(is it inline, its body) of the first function of that name with a body"""
    m = re.search(r"^static (inline )?[\w ]+?\*?f\d+_%s\([^;{]*\) \{\n(.*?)^\}" % name, c, re.M | re.S)
    return (bool(m[1]), m[2]) if m else (None, "")


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--no-wasm", action="store_true")
    a = ap.parse_args()
    elm = os.path.abspath(a.elm); ok = []; bad = []
    tmp = tempfile.mkdtemp(dir=os.environ.get("TMPDIR"), prefix="constlet-")
    wasm = not a.no_wasm

    def say(good, what, detail=""):
        (ok if good else bad).append(what)
        if not good: print("FAIL %s %s" % (what, detail))

    d = os.path.join(tmp, "p"); shutil.copytree(HERE, d, ignore=shutil.ignore_patterns("elm-stuff", "run.py"))

    def make(out, *flags, **more):
        env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home), **more)
        p = subprocess.run([elm, "make", "src/Constlet.fmn", "--output=" + out, *flags], cwd=d, env=env, capture_output=True, text=True, timeout=300)
        say(p.returncode == 0 and os.path.exists(os.path.join(d, out)), "compile " + out, (p.stdout + p.stderr)[-600:])

    def build(job):
        cc, flags, c, exe = job
        if c is None: return None                                       # built by the compiler
        if cc == "wasm":
            b = subprocess.run([os.path.join(SDK, "bin", "clang"), "-w", "-ffp-contract=off", *flags, c, "-o", exe], cwd=d, capture_output=True, text=True)
        else:
            b = subprocess.run([cc, *WARN, *(QUIET.get(c, [])), *flags, c, "-o", exe, "-lm", "-lpthread"], cwd=d, capture_output=True, text=True)
        return None if b.returncode == 0 and not b.stderr else b.stderr[-400:] or "exit %d" % b.returncode

    def run(cc, exe):
        env = dict(os.environ, ASAN_OPTIONS="detect_leaks=0") if exe in mt else None      # the runtime keeps a thread's drop stack
        r = subprocess.run((["wasmtime", "run", exe] if cc == "wasm" else [*CAP, os.path.join(d, exe)]), cwd=d, env=env, capture_output=True, text=True, timeout=120)
        return (r.stdout, r.stderr) if r.returncode == 0 else (None, "exit %d %s" % (r.returncode, r.stderr[-400:]))

    try:
        both = {"FIRMIANA_NO_CONSTLET": "1", "FIRMIANA_NO_MAPINLINE": "1"}
        make("on.c", "--rc"); make("norc.c", "--no-rc"); make("off.c", "--rc", **both); make("mt.c", "--rc", FIRMIANA_MT="1")
        make("split", "--debug", FIRMIANA_SPLIT_LIMIT="0")
        O2, DROP = ["-O2", "-DFMN_STATS"], ["-O1", "-DFMN_DROP_ALL", "-DFMN_STATS"]
        live, free = r" live 0 ", r"FMN_DROP_ALL: \d+ objects checked, 0 bad, 0 live after the free"
        outs = [("gcc", O2, "on.c", live), ("gcc", O2, "off.c", live), ("clang", O2, "on.c", live), ("gcc", ["-O2", "-DFMN_CHECK"], "on.c", None), ("gcc", SAN, "on.c", None),
                ("gcc", DROP, "on.c", free), ("gcc", ["-O1"], "norc.c", None), ("gcc", O2, "mt.c", live), ("gcc", SAN, "mt.c", None), ("cc", [], None, None)]
        outs += [("wasm", O2, "on.c", live)] if wasm else []
        jobs = [(cc, fl, c, "x%d" % k if c else "split") for k, (cc, fl, c, _) in enumerate(outs)]
        mt = {j[3] for j in jobs if j[2] == "mt.c"}
        with ThreadPoolExecutor(2) as pool: errs = list(pool.map(build, jobs))
        want = open(os.path.join(HERE, "..", "expected", "constlet.out"), encoding="utf-8").read()
        dups = {}
        for (cc, fl, c, exe), err, (_, _, _, line) in zip(jobs, errs, outs):
            out, text = run(cc, exe) if err is None else (None, err)
            say(out == want and (line is None or re.search(line, text)), "output %s %s %s" % (c or "divided", cc, " ".join(fl[:2])), text[-300:] if out is None else "differs" if out != want else text[-300:])
            m = re.search(r"\bdups? (\d+)", text)
            if m: dups.setdefault(c, int(m[1]))

        on, off = (open(os.path.join(d, f), encoding="utf-8").read() for f in ("on.c", "off.c"))
        for f in READ:
            say("fmn_drop(" not in function(on, f)[1] and "fmn_dup(" not in function(on, f)[1] and function(on, f)[1], "text: %s counts nothing" % f)
            say("fmn_dup(" in function(off, f)[1], "text: %s counts without the rule" % f)
        for f in INLINE:
            say(function(on, f)[0] is True and function(off, f)[0] is False, "text: %s is inline" % f, "%s %s" % (function(on, f)[0], function(off, f)[0]))
        say(0 < dups.get("on.c", 0) < dups.get("off.c", 0), "off: more dups", str(dups))

        checks = 24 if wasm else 23      # 5 compiles, 10 outputs (11), 8 texts, 1 off
        if len(ok) + len(bad) < checks: say(False, "checks", "%d run, at least %d expected" % (len(ok) + len(bad), checks))
        print("constlet: %d ok, %d failures; %s dups, %s without the rule" % (len(ok), len(bad), dups.get("on.c"), dups.get("off.c")))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
