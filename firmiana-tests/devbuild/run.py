#!/usr/bin/env python3
"""Gate step `devbuild` (DEV-1, docs/notes/DEV-1.md): development builds, `fmn make --output=PROG`.

command   what is a development build (the line it prints, its C, --optimize, --dev, the refusals), the C compiler that it takes
          (a PATH of stubs that note their name), and that builds of one kind leave nothing behind for the other
growth    src/Main.fmn, one small loop per mode, each at N, 2N and 4N: output equal to the production build (gcc -O2); in the
          development build (tcc) at most 50 vector copies, instructions growing at most 5 times, and a stack within STACK
suite     the programs of ../runall/suite.json against their goldens, built by the development build
programs  ../programs against their production builds

same      (with --against BIN; step `devself`: BIN is the self-hosted compiler) the --dev C and the production C of BIN are those of --elm

usage: run.py --elm BIN --elm-home DIR [--only command,growth,suite,programs,same] [--against BIN] [--modes vset,vclo] [--keep]
last line: devbuild: N ok, 0 failed
"""
import argparse, concurrent.futures as cf, glob, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
TESTS = os.path.dirname(HERE)
RT = os.path.join(os.path.dirname(TESTS), "runtime")
RUNALL = os.path.join(TESTS, "runall")
sys.dont_write_bytecode = True
sys.path.insert(0, RUNALL)
import run_all      # noqa: E402  (normalize_c)

CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "timeout", "-k", "5"]
NOTE = "Development build:"
N = 5000

# the passes that a development build leaves out (Firmiana.DevBuild), each by its own switch: with all of them set, the production C is the
# development C
OFF = """KNOWN K4 LISTFUSE ITERFUSE RECABI LIFT CTE HOIST STRIDEGUARD RANGEGUARD VECLOOP QUERYBOUND UDIV UNROLL LEAFINLINE VECOPS MAPINLINE REUSE_CALL
REUSE_YIELD COLD_STORE RECCOPY VOLATILE_LOADS VOLATILE_ARMS POPCNT REUSE_TREES REUSE_ARMS REUSE_KEEP REUSE_CALLERS BORROW_PATH""".split()

# KB of stack at 4N = 20,000 steps, about 1.3 times what was measured (25 Dec 2026). tcc makes no tail calls: mutual recursion, continuations
# and recursion that is not a loop take stack for every step. Every other mode must stay under STACK_MAX, whatever N is.
STACK = {"mutual": 830, "state": 17500, "cps": 10200, "mapRec": 2900, "bumpRec": 2900, "vmonad": 17500, "prec": 111000, "pbind": 88000}
STACK_MAX = 330
QUADRATIC = {"dvec", "sappend", "sappend3", "srecord", "sfold"}      # in the production build too: s ++ t repeated, Dict.update of a vector
COPIES = {"dvec"}
SMALL = {"vlazy": 100}      # a copy for every step in the production build too: the output only, at this N


class T:
    def __init__(self): self.ok = self.bad = 0

    def check(self, name, problem):
        if problem: self.bad += 1; print("FAIL %s: %s" % (name, str(problem)[-1500:]), flush=True)
        else: self.ok += 1; print("ok   %s" % name, flush=True)


def sh(cmd, cwd, env, limit=120):
    p = subprocess.run(CAP + [str(limit)] + cmd, cwd=cwd, env=env, capture_output=True, text=True, errors="replace")
    return p.returncode, p.stdout, p.stderr


def make(a, d, src, *flags, env=None):
    rc, o, e = sh([a.elm, "make", src, *flags], d, env or a.env)
    return rc, o + e


def project(d, src, elm_json):
    os.makedirs(d)
    shutil.copytree(src, os.path.join(d, "src")); shutil.copy(elm_json, os.path.join(d, "elm.json"))
    return d


def read(*path):
    with open(os.path.join(*path), "rb") as f: return f.read()


# COMMAND

HELLO = """module Main exposing (main)


main : Program () () ()
main =
    Platform.worker
        { init = \\_ -> ( Debug.log "sum" (List.sum (List.map (\\x -> x * x) (List.range 1 10))) |> (\\_ -> ()), Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""


def command(a, t, tmp):
    d = os.path.join(tmp, "command"); project(d, os.path.join(HERE, "src"), os.path.join(HERE, "elm.json"))
    src = "src/Main.fmn"

    def run(prog): return sh(["./" + prog, "vset", "1000"], d, a.env)

    def built(name, prog, flags, dev):
        rc, o = make(a, d, src, "--output=" + prog, *flags)
        said = NOTE in o and "--optimize" in o
        t.check(name, o if rc else "the line is %s: %s" % ("missing" if dev else "there", o) if said != dev
                else o if o.count(NOTE) != int(dev) else None)
        if prog.endswith(".c"): return
        rc, o, e = run(prog); want.setdefault("out", o)
        t.check(name + ", run", "exit %d, %r %s" % (rc, o, e) if rc or not o or o != want["out"] else None)

    want = {}
    built("x.c is production C", "first.c", [], False)
    built("an executable is a development build", "dev", [], True)
    built("--optimize is a production build", "prod", ["--optimize"], False)
    built("--debug is no development build", "dbg", ["--debug"], False)
    built("--dev with an executable", "dev2", ["--dev"], True)
    built("--dev with C", "dev.c", ["--dev"], True)
    built("x.c after development builds", "again.c", [], False)
    if t.bad == 0:
        t.check("development builds leave production C alone", None if read(d, "first.c") == read(d, "again.c") else "first.c and again.c differ")
        t.check("--dev C is not production C", None if read(d, "first.c") != read(d, "dev.c") else "equal")
        rc, o = make(a, d, src, "--output=off.c", env=dict(a.env, **{"FIRMIANA_NO_" + x: "1" for x in OFF}))
        # INTEG-37: a development build also defines FMN_DEV (fmn_stack.h's hint): one line, at the top of the C
        dev = read(d, "dev.c")
        t.check("--dev C is the C without the %d passes, plus `#define FMN_DEV 1`" % len(OFF), o if rc else None if dev.count(b"#define FMN_DEV 1\n") == 1 and read(d, "off.c") == dev.replace(b"#define FMN_DEV 1\n", b"", 1) else "off.c and dev.c differ")

    for name, flags, text in [
            ("--dev --optimize", ["--dev", "--optimize", "--output=no"], "TWO KINDS OF BUILD"),
            ("--dev --debug", ["--dev", "--debug", "--output=no"], "TWO KINDS OF BUILD"),
            ("--dev with JavaScript", ["--dev", "--output=no.js"], "NO DEVELOPMENT BUILD"),
            ("--dev with WebAssembly", ["--dev", "--target=wasm", "--output=no.wasm"], "NO DEVELOPMENT BUILD")]:
        rc, o = make(a, d, src, *flags)
        t.check(name + " is refused", None if rc and text in o and not glob.glob(os.path.join(d, "no*")) else "exit %d: %s" % (rc, o))
    compilers(a, t, tmp)


def compilers(a, t, tmp):
    """the C compiler of a development build: --cc, CC, tcc, clang, gcc; not tcc for a program that reaches Concurrent or has C of its own"""
    elm_json = os.path.join(HERE, "elm.json")
    plain = os.path.join(tmp, "cc-plain"); os.makedirs(os.path.join(plain, "src")); shutil.copy(elm_json, plain)
    with open(os.path.join(plain, "src", "Main.fmn"), "w") as f: f.write(HELLO)
    conc = os.path.join(tmp, "cc-conc"); project(conc, os.path.join(TESTS, "t1a", "src"), os.path.join(TESTS, "t1a", "elm.json"))
    shim = os.path.join(tmp, "cc-shim"); shutil.copytree(plain, shim); shutil.copytree(os.path.join(HERE, "shim", "c"), os.path.join(shim, "c"))
    m = json.load(open(os.path.join(shim, "elm.json"))); m["firmiana"] = {"c-ffi": {"sources": ["c/shim.c"]}}
    json.dump(m, open(os.path.join(shim, "elm.json"), "w"))
    have = {c: shutil.which(c) for c in ("tcc", "clang", "gcc")}
    gone = [c for c in have if not have[c]]
    if gone: print("note: not installed, their cases are left out: " + ", ".join(gone))

    def case(name, d, src, path, want, flags=(), cc=None):
        if any(c in gone for c in (*path, want)): return
        bins = tempfile.mkdtemp(prefix="stubs.", dir=tmp); log = os.path.join(bins, "log")
        for c in path:
            with open(os.path.join(bins, c), "w") as f:
                f.write('#!/bin/sh\necho %s >> %s\nPATH="%s"; export PATH\nexec %s "$@"\n' % (c, log, os.environ["PATH"], have[c]))
            os.chmod(os.path.join(bins, c), 0o755)
        env = {k: v for k, v in a.env.items() if k != "CC"}
        env["PATH"] = bins
        if cc: env["CC"] = cc
        out = os.path.join(bins, "prog")
        p = subprocess.run([CAPPED] + CAP[1:-3] + [shutil.which("timeout"), "120", a.elm, "make", src, "--output=" + out, *flags],
                           cwd=d, env=env, capture_output=True, text=True)
        used = sorted(set(open(log).read().split())) if os.path.exists(log) else []
        t.check("C compiler, " + name, p.stdout + p.stderr if p.returncode else None if used == [want] else "ran %s, not %s" % (used, want))

    every = ("tcc", "clang", "gcc")
    case("tcc first", plain, "src/Main.fmn", every, "tcc")
    case("clang without tcc", plain, "src/Main.fmn", ("clang", "gcc"), "clang")
    case("gcc alone", plain, "src/Main.fmn", ("gcc",), "gcc")
    case("CC", plain, "src/Main.fmn", every, "gcc", cc="gcc")
    case("--cc over CC", plain, "src/Main.fmn", every, "clang", flags=["--cc=clang"], cc="gcc")
    case("Concurrent skips tcc", conc, "src/T1aMailbox.fmn", every, "clang")
    case("Concurrent, --cc=tcc", conc, "src/T1aMailbox.fmn", every, "tcc", flags=["--cc=tcc"])
    case("C of the project skips tcc", shim, "src/Main.fmn", every, "clang")


# GROWTH

def growth(a, t, tmp):
    prod = project(os.path.join(tmp, "prod"), os.path.join(HERE, "src"), os.path.join(HERE, "elm.json"))
    dev = project(os.path.join(tmp, "dev"), os.path.join(HERE, "src"), os.path.join(HERE, "elm.json"))
    tcc = "tcc" if shutil.which("tcc") else "gcc"
    if tcc == "gcc": print("note: tcc is not installed; the development C is built with gcc -O0")
    probe = os.path.join(tmp, "probe.so")
    rc, o, e = sh(["gcc", "-O1", "-shared", "-fPIC", os.path.join(HERE, "probe.c"), "-o", probe, "-ldl"], tmp, a.env)
    if rc: t.check("probe.c", e); return

    def build(d, flags, cc):
        rc, o = make(a, d, "src/Main.fmn", "--output=main.c", *flags)
        for exe, more in (("s", ["-DFMN_STATS"]), ("r", [])) if not rc else ():
            rc, _, o = sh(cc + ["-std=c99", "-w", "-ffp-contract=off", "-I" + RT, *more, "main.c", "-o", exe, "-lm", "-lpthread"], d, a.env)
            if rc: break
        return o if rc else None
    with cf.ThreadPoolExecutor(2) as ex:
        bad = [f.result() for f in (ex.submit(build, prod, [], ["gcc", "-O2"]), ex.submit(build, dev, ["--dev"], [tcc] if tcc == "tcc" else ["gcc", "-O0"]))]
    t.check("growth: the production build", bad[0]); t.check("growth: the development build", bad[1])
    if any(bad): return
    perf = shutil.which("perf") and subprocess.run(["perf", "stat", "-e", "instructions:u", "true"], capture_output=True).returncode == 0
    if not perf: print("note: perf cannot count here; the growth of the instructions is not tested")

    def limited(cmd, env):
        try: return subprocess.run(["prlimit", "--data=1500000000", *cmd], env=env, capture_output=True, text=True, timeout=60)
        except subprocess.TimeoutExpired: return subprocess.CompletedProcess(cmd, 124, "", "timeout")

    def one(m, n):
        args = [m, str(n)]
        p = limited([os.path.join(prod, "r"), *args], a.env)
        q = limited([os.path.join(dev, "s"), *args], dict(a.env, LD_PRELOAD=probe))
        stats = q.stderr.split("FMN_STATS:")[-1]

        def get(k):
            x = re.search(r"\b" + k + r" (\d+)", stats)
            return int(x.group(1)) if x else None
        ins = None
        if perf:
            r = limited(["perf", "stat", "-x,", "-e", "instructions:u", os.path.join(dev, "r"), *args], a.env)
            v = [int(l.split(",")[0]) for l in r.stderr.splitlines() if l.split(",")[0].isdigit()]
            ins = v[0] if v and r.returncode == 0 else None
        return dict(prod=p, dev=q, copied=get("copied"), vec=get("vec_copy"), stack=get("STACK_KB"), ins=ins)

    def judge(m, ns, rs):
        out = []
        for n, r in zip(ns, rs):
            p, q = r["prod"], r["dev"]
            if p.returncode or not p.stdout: out.append("n %d: production exit %d %s" % (n, p.returncode, p.stderr[-200:]))
            if q.returncode: out.append("n %d: development exit %d %s" % (n, q.returncode, q.stderr[-200:]))
            elif p.stdout != q.stdout: out.append("n %d: output %r, production %r" % (n, q.stdout[:80], p.stdout[:80]))
        if out or m in SMALL: return "; ".join(out)
        last = rs[-1]
        if None in (last["copied"], last["vec"], last["stack"]): return "no counters: " + last["dev"].stderr[-300:]
        copies = last["copied"] + last["vec"]
        if copies > 50 and m not in COPIES: out.append("%d copies" % copies)
        if last["stack"] > STACK.get(m, STACK_MAX): out.append("stack %s KB, limit %d" % ([r["stack"] for r in rs], STACK.get(m, STACK_MAX)))
        if perf and m not in QUADRATIC:
            if None in (rs[0]["ins"], last["ins"]): out.append("no instruction count")
            elif last["ins"] > 5 * rs[0]["ins"]: out.append("instructions grow %.1f times from n to 4n" % (last["ins"] / rs[0]["ins"]))
        return "; ".join(out)

    modes = re.findall(r'^        "(\w+)" ->', open(os.path.join(HERE, "src", "Main.fmn")).read(), re.M)
    if len(modes) < 50: t.check("growth: the modes of Main.fmn", "only %d found" % len(modes))
    if a.modes: modes = [m for m in modes if m in a.modes.split(",")]
    with cf.ThreadPoolExecutor(2) as ex:
        jobs = [(m, ns, [ex.submit(one, m, n) for n in ns]) for m in modes for ns in [[SMALL[m]] if m in SMALL else [N, 2 * N, 4 * N]]]
        for m, ns, fs in jobs: t.check("growth %s" % m, judge(m, ns, [f.result() for f in fs]))

    # LEVEL1-CI: where the stack pages are (probe_map.h), each program twice; set by the GitHub workflow
    if not os.environ.get("DEVBUILD_MAP"): return
    for m in [m for m in ("bump", "dinsert", "ploop") if m in modes]:
        for n in (2 * N, 4 * N):
            for k in (1, 2):
                q = limited([os.path.join(dev, "s"), m, str(n)], dict(a.env, LD_PRELOAD=probe, PROBE_MAP="1"))
                for line in q.stderr.splitlines():
                    if line.startswith(("MAP ", "STACK_KB ")): print("note: map %s %d run %d: %s" % (m, n, k, line), flush=True)


# SUITE, PROGRAMS

def suite(a, t, tmp):
    def one(x):
        ref = open(os.path.join(RUNALL, "golden", x["name"] + ".txt"), encoding="utf-8").read().split("\n")[:-1]
        src = os.path.realpath(os.path.join(RUNALL, x["fmn"])); root = os.path.dirname(src)
        while not os.path.exists(os.path.join(root, "elm.json")): root = os.path.dirname(root)
        d = os.path.join(tmp, "suite-" + x["name"]); shutil.copytree(root, d, ignore=shutil.ignore_patterns("elm-stuff", "firmiana-stuff"))
        rc, o = make(a, d, os.path.relpath(src, root), "--output=prog")
        if rc or NOTE not in o: return o or "no line"
        rc, o, e = sh(["./prog"], d, a.env, 600)
        if rc: return "exit %d %s" % (rc, e[-300:])
        lines = run_all.normalize_c(o, x["c"].get("sub", []))
        return None if lines == ref else "output differs: %r" % (next((p for p in zip(ref + [None], lines + [None]) if p[0] != p[1]), None),)
    tests = json.load(open(os.path.join(RUNALL, "suite.json")))["tests"]
    with cf.ThreadPoolExecutor(2) as ex:
        for x, r in zip(tests, ex.map(one, tests)): t.check("suite " + x["name"], r)


def programs(a, t, tmp):
    here = os.path.join(TESTS, "programs")
    names = sorted(n for n in os.listdir(here) if n[:2].isdigit())

    def one(n):
        d = project(os.path.join(tmp, "p-" + n), os.path.join(here, n, "src"), os.path.join(here, n, "elm.json"))
        rc, o = make(a, d, "src/Main.fmn", "--output=prod.c")      # not --optimize, which refuses Debug
        if not rc: rc, _, o = sh(["gcc", "-std=c99", "-w", "-ffp-contract=off", "-O1", "prod.c", "-o", "prod", "-lm"], d, a.env)
        if rc: return "production: " + o
        rc, o = make(a, d, "src/Main.fmn", "--output=dev")
        if rc: return "development: " + o
        p, q = sh(["./prod"], d, a.env), sh(["./dev"], d, a.env)
        return None if p == q and p[0] == 0 else "exit %d and %d, output %s" % (p[0], q[0], "equal" if p[1:] == q[1:] else "differs")
    with cf.ThreadPoolExecutor(2) as ex:
        for n, r in zip(names, ex.map(one, names)): t.check("program " + n, r)


def same(a, t, tmp):
    here = os.path.join(TESTS, "programs")
    dirs = [("growth", HERE)] + [(n, os.path.join(here, n)) for n in sorted(os.listdir(here)) if n[:2].isdigit()]

    def one(x):
        got = []
        for k, elm in enumerate((a.elm, a.against)):
            d = project(os.path.join(tmp, "same-%d-%s" % (k, x[0])), os.path.join(x[1], "src"), os.path.join(x[1], "elm.json"))
            for flags in ([], ["--dev"]):
                rc, o, e = sh([elm, "make", "src/Main.fmn", "--output=x.c", *flags], d, a.env)
                if rc: return "%s %s: %s" % (elm, flags, o + e)
                got.append(read(d, "x.c"))
        return None if got[:2] == got[2:] else "production C %s, development C %s" % tuple("equal" if got[i] == got[i + 2] else "differs" for i in (0, 1))
    with cf.ThreadPoolExecutor(2) as ex:
        for x, r in zip(dirs, ex.map(one, dirs)): t.check("same C " + x[0], r)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--only", default="command,growth,suite,programs"); ap.add_argument("--modes"); ap.add_argument("--against"); ap.add_argument("--keep", action="store_true")
    a = ap.parse_args()
    a.elm = os.path.abspath(a.elm)
    if a.against: a.against = os.path.abspath(a.against)
    elif "same" in a.only.split(","): ap.error("same needs --against")
    a.env = {k: v for k, v in os.environ.items() if k != "FIRMIANA_HOME" and not k.startswith("FIRMIANA_NO_") and k != "CC"}
    a.env["ELM_HOME"] = os.path.abspath(a.elm_home)
    t, tmp = T(), tempfile.mkdtemp(prefix="devbuild.")
    try:
        for part in a.only.split(","): {"command": command, "growth": growth, "suite": suite, "programs": programs, "same": same}[part](a, t, tmp)
    finally:
        if a.keep: print("kept " + tmp)
        else: shutil.rmtree(tmp, ignore_errors=True)
    print("devbuild: %d ok, %d failed" % (t.ok, t.bad))
    return 1 if t.bad else 0


if __name__ == "__main__": sys.exit(main())
