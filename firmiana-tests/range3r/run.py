#!/usr/bin/env python3
"""run.py -- RANGE-3 soundness review: programs with the range guard on against the same programs with it off.

cases/*.fmn are written by hand; --gen A..B adds the random programs of gen.py with those seeds. For each program:
  * C with the pass (--rc), with FIRMIANA_NO_RANGEGUARD=1 (--rc), and with --no-rc;
  * on and off: gcc, ASan + UBSan, -DFMN_CHECK (every index, count and unique claim tested), -DFMN_DROP_ALL, -DFMN_STATS: equal output, equal
    exit, equal counts (allocations, dups, drops, updates in place, copies), nothing left alive;
  * on: clang with ASan + UBSan without FMN_CHECK (the accesses of the fast loop as they are), gcc -O2 and -O3, clang -O2: equal output.
A case may say `-- EXIT n` (it ends with that status: a panic), `-- GUARDS n` (the number of fast loops), `-- SOURCES` (needs gen).
  python3 firmiana-tests/range3r/run.py --elm BIN --elm-home DIR [--only A,B] [--gen 0..40] [--keep]
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SAN = ["-O1", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g", "-DFMN_NO_POOL", "-w"]
CHECK = ["-DFMN_CHECK", "-DFMN_DROP_ALL", "-DFMN_STATS"]
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}}, "test-dependencies": {"direct": {}, "indirect": {}}}
MAIN = """show : String -> a -> ()
show name value =
    always () (Debug.log name value)


all : List () -> ()
all _ =
    ()


main : Program () () ()
main =
    Platform.worker
        { init = \\_ -> ( all %s, Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""


CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
def cap(sec): return [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", str(sec)]


def compile_c(elm, home, work, name, tag, src, env_extra=None, flags=("--rc",), out="main.c"):
    d = os.path.join(work, name + "-" + tag)
    os.makedirs(os.path.join(d, "src"))
    open(os.path.join(d, "src", "Main.fmn"), "w").write(src)
    json.dump(ELM_JSON, open(os.path.join(d, "elm.json"), "w"))
    env = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}
    env.update(ELM_HOME=os.path.abspath(home), **ENV, **(env_extra or {}))
    p = subprocess.run(cap(300) + [os.path.abspath(elm), "make", "src/Main.fmn", "--output=" + out] + list(flags), cwd=d, env=env, capture_output=True, text=True)
    return d, p.returncode, p.stdout + p.stderr


def build_run(d, tag, cc, flags):
    main = "taken.c" if tag == "on-san" else "main.c"
    p = subprocess.run(cap(600) + [cc, "-std=c99", "-ffp-contract=off"] + flags + [main, "-o", tag, "-lm", "-lpthread"], cwd=d, capture_output=True, text=True)
    if p.returncode: return None, "%s failed: %s" % (tag, p.stderr[-1200:])
    return subprocess.run(cap(300) + ["./" + tag], cwd=d, capture_output=True, text=True, env=dict(os.environ, ASAN_OPTIONS="detect_leaks=0")), None


STATS = {}      # the sum of the range-guard counters of all programs


def counts(err): return [l for l in err.splitlines() if l.startswith("FMN_STATS") or "live" in l]


def wasm(elm, home, work, name, src, base):
    """the same program as a wasm32 command under wasmtime: the output of the C with the guard off, and the guard is in it"""
    d, rc, msg = compile_c(elm, home, work, name, "wasm", src, {"FIRMIANA_KNOWN_STATS": "1"}, ["--target=wasm"], "main.wasm")
    if rc: return ["wasm compile: " + msg[-900:]]
    p = subprocess.run(cap(300) + ["wasmtime", "main.wasm"], cwd=d, capture_output=True, text=True)
    n = sum(int(x) for x in re.findall(r'"range-guard",(\d+)', msg))
    WASM["fast loops"] = WASM.get("fast loops", 0) + n
    if (p.returncode != 0) != (base.returncode != 0) or p.stdout != base.stdout: return ["wasm: exit %d, output %s" % (p.returncode, "equal" if p.stdout == base.stdout else "differs"), p.stderr[-500:]]
    return []


WASM = {}
TAKEN = []
WEAKEN = False
ENV = {}      # --env: switches of the compiler for every build (FIRMIANA_NO_HOIST=1, FIRMIANA_HOIST_DISPATCH=1)


def check(elm, home, work, name, src, with_wasm=False):
    """-> (problems, number of fast loops)"""
    don, r1, m1 = compile_c(elm, home, work, name, "on", src, {"FIRMIANA_KNOWN_STATS": "1"})
    doff, r2, m2 = compile_c(elm, home, work, name, "off", src, {"FIRMIANA_NO_RANGEGUARD": "1"})
    dno, r3, m3 = compile_c(elm, home, work, name, "norc", src, None, ["--no-rc"])
    if r1 or r2 or r3: return ["compile: " + (m1 if r1 else m2 if r2 else m3)[-1500:]], 0
    guards = len(re.findall(r"^  if \(__builtin_expect\(rg_fast, 1\)\) \{  /\* range guard: ", open(os.path.join(don, "main.c")).read(), re.M))
    want_exit = int((re.search(r"^-- EXIT (\d+)$", src, re.M) or [0, 0])[1])
    bad = []
    m = re.search(r"^-- GUARDS (\d+)$", src, re.M)
    if m and int(m[1]) != guards: bad.append("%d fast loops, expected %s (%s)" % (guards, m[1], re.findall(r'range-guard[^)]*', m1)))
    # count the calls that go over to a fast loop (the sanitized build only); --weaken: every condition one element too generous
    c = open(os.path.join(don, "main.c")).read()
    if WEAKEN: c = re.sub(r" - 1 - rg_x\)", r" - rg_x)", re.sub(r"rg_x < (FMN_VECTOR_LEN\(\w+\)|\([^()]*\([^()]*\)[^()]*\([^()]*\)\))", r"rg_x <= \1", c))
    open(os.path.join(don, "main.c"), "w").write(c)
    open(os.path.join(don, "taken.c"), "w").write('#include <stdio.h>\nstatic long rg_taken;\n__attribute__((destructor)) static void rg_report(void) { fprintf(stderr, "TAKEN %ld\\n", rg_taken); }\n'
                                                  + re.sub(r"^  if \(__builtin_expect\(rg_fast, 1\)\) \{", "  if (rg_fast && ++rg_taken) {", c, flags=re.M))
    legs = [("off-san", doff, "gcc", SAN + CHECK), ("on-san", don, "gcc", SAN + CHECK), ("on-clang-san", don, "clang", SAN), ("on-O2", don, "gcc", ["-O2", "-w"]),
            ("on-O3", don, "gcc", ["-O3", "-march=native", "-w"]), ("on-clang", don, "clang", ["-O2", "-w"]), ("norc", dno, "gcc", ["-O2", "-w"])]
    base = None
    for tag, d, cc, flags in legs:
        p, err = build_run(d, tag, cc, flags)
        if err: bad.append(err); continue
        if base is None: base = p
        if p.returncode != want_exit: bad.append("%s: exit %d: %s" % (tag, p.returncode, p.stderr[-900:]))
        if p.stdout != base.stdout or not p.stdout.strip():
            a, b = p.stdout.splitlines(), base.stdout.splitlines()
            bad.append("%s: output differs: %s" % (tag, next(((x[:300], y[:300]) for x, y in zip(a, b) if x != y), (len(a), len(b)))))
        if tag == "on-san":
            TAKEN.append(int((re.findall(r"^TAKEN (\d+)", p.stderr, re.M) or ["0"])[0]))
            if counts(p.stderr) != counts(base.stderr) or (not want_exit and not counts(p.stderr)): bad.append("counts differ:\n   on  %s\n   off %s" % (counts(p.stderr), counts(base.stderr)))
            if not want_exit and " 0 bad, 0 live" not in p.stderr: bad.append("left alive: " + p.stderr[-300:])
    if with_wasm: bad += wasm(elm, home, work, name, src, base)
    STATS.update({k: STATS.get(k, 0) + int(n) for k, n in re.findall(r'\("(range-guard[^"]*)",(\d+)\)', m1)})
    return bad, guards


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--only", default=""); ap.add_argument("--gen", default=""); ap.add_argument("--wasm", action="store_true"); ap.add_argument("--keep", action="store_true")
    ap.add_argument("--weaken", action="store_true", help="make every condition one element too generous: programs must fail")
    ap.add_argument("--env", action="append", default=[], metavar="K=V")
    a = ap.parse_args()
    ENV.update(e.split("=", 1) for e in a.env)
    global WEAKEN; WEAKEN = a.weaken
    sys.path.insert(0, HERE)
    work = tempfile.mkdtemp(prefix="range3r-")
    progs = [(f[:-4], open(os.path.join(HERE, "cases", f)).read()) for f in sorted(os.listdir(os.path.join(HERE, "cases"))) if f.endswith(".fmn")]
    if a.only == "none": progs = []
    elif a.only: progs = [p for p in progs if p[0] in a.only.split(",")]
    if a.gen:
        import gen
        lo, hi = map(int, a.gen.split(".."))
        progs += [("Gen%d" % s, gen.program(s)) for s in range(lo, hi)]
    fails = total = 0
    for name, src in progs:
        bad, guards = check(a.elm, a.elm_home, work, name, src, a.wasm)
        total += guards
        print(("FAIL %-14s %d fast loops; " % (name, guards) + "; ".join(bad)) if bad else "ok   %-14s %d fast loops, taken %d times" % (name, guards, TAKEN[-1])); sys.stdout.flush()
        fails += bool(bad)
        if not bad or not a.keep:
            for t in ("on", "off", "norc", "wasm"): shutil.rmtree(os.path.join(work, name + "-" + t), ignore_errors=True)
    print("range3r: %d programs, %d fast loops taken %d times, %d failed" % (len(progs), total, sum(TAKEN), fails))
    print("range3r: counters %s%s" % (STATS, ", wasm %s" % WASM if a.wasm else ""))
    if a.keep: print("kept " + work)
    else: shutil.rmtree(work, ignore_errors=True)
    sys.exit(1 if fails else 0)


if __name__ == "__main__": main()
