#!/usr/bin/env python3
"""run.py -- PT-1 (Firmiana.Mono.StrideGuard, StrideGuardCheck; docs/notes/PT-1.md): the bounds tests of a plain tail loop, made once before it.

  * bounds.py: every term of the condition at its boundary, on both sides, for a in {1, 8, 64}, k in {0, 6, 50}, up and down: the output and the
    number of calls that take the fast loop are those of a model in Python. Then the same binary with one term of every condition left out
    (SG_DROP=TERM), term by term: each must give a wrong output, stop (FMN_CHECK, UBSan), or take the fast loop too often;
  * cases/*.fmn (`-- EXPECT counter n`: exact, a "stride-guard.." counter that is not named must be absent; `-- TAKEN n`);
  * --gen A..B: random programs (tailgen.py).
For each program: C with the pass, with FIRMIANA_NO_STRIDEGUARD=1 and with --no-rc (which never has it); gcc with ASan, UBSan, FMN_CHECK
(every index, count and unique claim tested, in the fast loop too), FMN_DROP_ALL and FMN_STATS with and without the pass: equal output and
equal counts, nothing left alive; clang with ASan + UBSan and no FMN_CHECK, gcc -O3, clang -O2, tcc, --no-rc: equal output. The C differs
only by the fast loops, their conditions and the copies of helpers. Cases without `-- FAULTS no`: every fault FIRMIANA_RC_MUTATE=tN must be rejected.
  * --wasm: the cases as wasm32 commands too; --mt: mt.fmn, fast loops on worker threads; --depth: the deepest recursion through a loop.

  python3 firmiana-tests/strideguard/run.py --elm BIN --elm-home DIR [--only NAME,..|none] [--gen 0..20] [--wasm] [--mt] [--depth] [--keep]
At most two programs run at a time. Exit status 1 when a check fails."""
import argparse, concurrent.futures, os, re, shutil, subprocess, sys, tempfile
os.environ["FMN_STRICT_CHECKS"] = "1"      # CHECK-FALLBACK: a program that a checker refuses is an error

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "range3r"))
import run as R  # noqa: E402  (firmiana-tests/range3r/run.py)
sys.path.insert(1, HERE); import bounds, tailgen  # noqa: E402

BRANCH = re.compile(r"^  if \(__builtin_expect\(rg_fast, 1\)\) \{  /\* stride guard: ", re.M)
OFF = {"FIRMIANA_NO_STRIDEGUARD": "1"}
PRE = """#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static long rg_taken;
static int sg_drop(const char *t) { static const char *d; if (!d) { d = getenv("SG_DROP"); if (!d) d = ""; } return strcmp(d, t) == 0; }
__attribute__((destructor)) static void rg_report(void) { fprintf(stderr, "TAKEN %ld\\n", rg_taken); }
"""
POOL = concurrent.futures.ThreadPoolExecutor(2)


def conditions(c):
    """the C with a count of the calls that take a fast loop, and with every term of every condition behind sg_drop(TERM)"""
    def cond(m):
        ts = m[1].split(" && ")
        up = " < " in ts[1]
        # in a down loop or behind a literal step the later terms move up: a name comes from the text and the place
        out, step = [], [t for t in ts if re.fullmatch(r"\w+ > 0", t) or t.endswith("<= INT64_C(4611686018427387904)")]
        for i, t in enumerate(ts):
            name = ("s>0" if t.endswith("> 0") else "s<=2^62") if up and t in step else bounds.term(t, i, up)
            out.append('(sg_drop("%s") || %s)' % (name, t))
        return "  int rg_fast = " + " && ".join(out) + ";\n"
    c = re.sub(r"^  int rg_fast = ([^\n]*);\n(?=(?:  v_\w+ = fmn_vector_own[^\n]*\n)*  if \(__builtin_expect\(rg_fast, 1\)\) \{  /\* stride)", cond, c, flags=re.M)
    c = re.sub(r"^  if \(__builtin_expect\(rg_fast, 1\)\) \{(?=  /\* stride)", "  if (rg_fast && ++rg_taken) {", c, flags=re.M)
    at = code(c)
    return c[:at] + PRE + c[at:]


def code(c):
    """where the program's own code begins (behind the runtime: its feature macros must come before the first #include)"""
    return re.search(r"^/\* c\d+ ", c, re.M).start()


def bare(c):
    """the C without the fast loops, their conditions and the copies of helpers; the numbers of temporaries and functions taken out"""
    c = c.replace("static inline FMN_ALWAYS_INLINE ", "static ")      # GG-1 rule 1: the leaves of the hot loops (Firmiana.Mono.LeafInline)
    fast = "".join(re.findall(r"^  if \(__builtin_expect\(rg_fast, 1\)\) \{  /\* stride guard: [^\n]*\n(.*?)^  \}\n", c, re.M | re.S))
    c = re.sub(r"^  if \(__builtin_expect\(rg_fast, 1\)\) \{  /\* stride guard: [^\n]*\n.*?^  \}\n", "", c, flags=re.M | re.S)
    c = re.sub(r"^  int64_t rg_c\d+ = [^\n]*\n", "", re.sub(r"^  int rg_fast = [^\n]*;\n(?=(?:  v_\w+ = fmn_vector_own[^\n]*\n)?  )", "", c, flags=re.M), flags=re.M) if fast else c
    while True:      # functions that only the fast loops (and other copies) call
        names = re.findall(r"^(?:static |FMN_\w+ )+\w[\w ]*?\*?(f\d+_\w+)\([^;\n]*\) \{$", c, re.M)
        dead = [f for f in names if re.search(r"\b%s\b" % f, fast) and len(re.findall(r"\b%s\b" % f, c)) <= 2]
        if not dead: break
        for f in dead:
            body = re.search(r"^(?:/\* c\d+ [^\n]*\*/\n)?[^\n]*\b%s\([^;\n]*\) \{\n.*?^\}\n" % f, c, re.M | re.S)[0]; fast += body[body.index("\n") + 1:]
            c = c.replace(body, "", 1)
            c = re.sub(r"^[^\n]*\b%s\([^\n]*\);\n" % f, "", c, flags=re.M)
    return re.sub(r"\n+", "\n", re.sub(r"(?<=[a-z_])\d+\b|(?<=\bf)\d+(?=_)|(?<=\bc)\d+\b", "", c))


def run_legs(legs):
    def one(leg):
        tag, d, cc, flags, main, env = leg
        p = subprocess.run(R.cap(600) + [cc, "-std=c99"] + ([] if cc == "tcc" else ["-ffp-contract=off"]) + flags + [main, "-o", tag, "-lm", "-lpthread"], cwd=d, capture_output=True, text=True)
        if p.returncode: return tag, None, "%s failed: %s" % (tag, p.stderr[-1200:])
        return tag, execute(d, tag, env), None
    return list(POOL.map(one, legs))


def execute(d, tag, env=None):
    return subprocess.run(R.cap(300) + ["./" + tag], cwd=d, capture_output=True, text=True, env=dict(os.environ, ASAN_OPTIONS="detect_leaks=0", **(env or {})))


def taken(p): return int((re.findall(r"^TAKEN (\d+)", p.stderr, re.M) or ["-1"])[0])


def build(a, work, name, src):
    three = list(POOL.map(lambda t: R.compile_c(a.elm, a.elm_home, work, name, t[0], src, t[1], t[2]),
                          [("on", {"FIRMIANA_KNOWN_STATS": "1"}, ["--rc"]), ("off", OFF, ["--rc"]), ("norc", None, ["--no-rc"])]))
    for _, rc, msg in three:
        if rc: raise RuntimeError("compile: " + msg[-1500:])
    return [d for d, _, _ in three], three[0][2]


def read(d): return open(os.path.join(d, "main.c")).read()


def check(a, work, name, src, lines=None, want_taken=None, faults=False):
    """-> (problems, fast loops, calls that took one, faults rejected)"""
    (don, doff, dno), msg = build(a, work, name, src)
    bad, con, coff = [], read(don), read(doff)
    n = len(BRANCH.findall(con))
    got = {k: int(v) for k, v in re.findall(r'\("(stride-guard[^"]*)",(\d+)\)', msg)}
    if got.get("stride-guard", 0) != n: bad.append("%d fast loops in the C, counters %s" % (n, got))
    want = {k: int(v) for k, v in re.findall(r"^-- EXPECT (\S+) (\d+)$", src, re.M)}
    if want and want != got: bad.append("counters %s, expected %s" % (got, want))
    if "stride guard: " in coff or "stride guard: " in read(dno): bad.append("a guard where the pass is off")
    if bare(con) != bare(coff): bad.append("the C differs outside the fast loops")
    open(os.path.join(don, "sw.c"), "w").write(conditions(con))
    legs = run_legs([("off-san", doff, "gcc", R.SAN + R.CHECK, "main.c", None), ("on-san", don, "gcc", R.SAN + R.CHECK, "sw.c", None),
                     ("on-clang-san", don, "clang", R.SAN, "main.c", None), ("on-O3", don, "gcc", ["-O3", "-march=native", "-w"], "main.c", None),
                     ("on-clang", don, "clang", ["-O2", "-w"], "main.c", None), ("on-tcc", don, "tcc", ["-w"], "main.c", None),
                     ("norc", dno, "gcc", ["-O2", "-w"], "main.c", None)])
    errs = [e for _, _, e in legs if e]
    if errs: return bad + errs, n, 0, 0
    base = legs[0][1]
    if lines is not None and [l.strip() for l in base.stdout.splitlines()] != lines:
        bad.append("not the model's output: %s" % str(next(((x[:300], y[:300]) for x, y in zip(base.stdout.splitlines(), lines) if x != y), "lines")))
    for tag, p, _ in legs:
        if p.returncode: bad.append("%s: exit %d: %s" % (tag, p.returncode, p.stderr[-900:]))
        if p.stdout != base.stdout or not p.stdout.strip():
            bad.append("%s: output differs: %s" % (tag, next(((x[:300], y[:300]) for x, y in zip(p.stdout.splitlines(), base.stdout.splitlines()) if x != y), "length")))
    on = legs[1][1]
    if R.counts(on.stderr) != R.counts(base.stderr) or not R.counts(on.stderr): bad.append("counts differ:\n   on  %s\n   off %s" % (R.counts(on.stderr), R.counts(base.stderr)))
    if " 0 bad, 0 live" not in on.stderr: bad.append("left alive: " + on.stderr[-300:])
    m = re.search(r"^-- TAKEN (\d+)$", src, re.M)
    expect = want_taken if want_taken is not None else int(m[1]) if m else None
    if expect is not None and taken(on) != expect: bad.append("%d calls took a fast loop, expected %d" % (taken(on), expect))
    k = 0
    if faults:
        def fault(k): return R.compile_c(a.elm, a.elm_home, work, name, "t%d" % k, src, {"FIRMIANA_RC_MUTATE": "t%d" % k})[1:]
        for k in range(0, 4000, 2):
            two, end = list(POOL.map(fault, (k, k + 1))), None
            for j, (rc, m) in enumerate(two):
                shutil.rmtree(os.path.join(work, "%s-t%d" % (name, k + j)), ignore_errors=True)
                if "there is no stride guard fault number" in m: end = k + j; break
                if rc == 0 or "stride guard check:" not in m: bad.append("fault t%d not rejected: %s" % (k + j, m[-200:] if rc else "built"))
            if end is not None: k = end; break
    if a.wasm and not name.startswith("Gen"):
        d, rc, m = R.compile_c(a.elm, a.elm_home, work, name, "wasm", src, None, ["--target=wasm"], "main.wasm")
        p = None if rc else subprocess.run(R.cap(300) + ["wasmtime", "main.wasm"], cwd=d, capture_output=True, text=True)
        if rc or p.returncode or p.stdout != base.stdout: bad.append("wasm: " + (m[-600:] if rc else "exit %d %s" % (p.returncode, p.stderr[-300:])))
    return bad, n, taken(on), k


def dropped(work, name, model_taken):
    """each term of the condition left out: seen by the output, by a stop, or by the number of fast calls"""
    d = os.path.join(work, name + "-on")
    good, bad, how = execute(d, "on-san"), [], []
    for t, p in zip(bounds.TERMS, POOL.map(lambda t: execute(d, "on-san", {"SG_DROP": t}), bounds.TERMS)):
        seen = "stops" if p.returncode else "wrong output" if p.stdout != good.stdout else "taken %d" % taken(p) if taken(p) != model_taken else None
        how.append("%s %s" % (t, seen))
        if not seen: bad.append("a condition without %s is not seen" % t)
    return bad, how


def threads(a, work):
    """mt.fmn: the same output with FMN_WORKERS 0 and 4, with and without the pass, at -O2 (5 runs) and under ThreadSanitizer"""
    src, bad, want, runs = open(os.path.join(HERE, "mt.fmn")).read(), [], None, 0
    don, doff = build_two(a, work, src)
    if len(BRANCH.findall(read(don))) < 3 or not re.search(r"define FMN_MT\b", read(don)): bad.append("mt.fmn: no fast loops, or no threads")
    legs = run_legs([("O2", don, "gcc", ["-O2", "-w"], "main.c", {"FMN_WORKERS": "4"}), ("O2", doff, "gcc", ["-O2", "-w"], "main.c", {"FMN_WORKERS": "4"}),
                     ("tsan", don, "gcc", ["-O1", "-g", "-w", "-fsanitize=thread"], "main.c", {"FMN_WORKERS": "4"})])
    for tag, p, e in legs:
        if e: bad.append(e); continue
        d = don if tag == "tsan" or p is legs[0][1] else doff
        for q in [p] + [execute(d, tag, {"FMN_WORKERS": w}) for w in (("0", "4", "4", "4") if tag == "O2" else ("4",))]:
            want = want or q.stdout; runs += 1
            if q.returncode or q.stdout != want or len(want) < 200 or "WARNING: ThreadSanitizer" in q.stderr: bad.append("mt %s: exit %d %s" % (tag, q.returncode, q.stderr[-500:]))
    return bad, runs


def build_two(a, work, src):
    ds = []
    for tag, env in (("on", {}), ("off", OFF)):
        d, rc, msg = R.compile_c(a.elm, a.elm_home, work, "mt", tag, src, env)
        if rc: raise RuntimeError("compile: " + msg[-1500:])
        ds.append(d)
    return ds


DEPTH = """

near : Int -> Vector Int -> Int
near d v =
    if d <= 0 then
        1

    else
        sum 0 (Vector.length v) v 0 + 3 * near (d - 1) v


tree : Int -> Vector Int -> Int
tree d v =
    if d <= 0 then
        1

    else
        kids 0 (Vector.length v) d v 0


kids : Int -> Int -> Int -> Vector Int -> Int -> Int
kids i end d v acc =
    if i >= end then
        acc

    else
        kids (i + 1) end d v (acc * 3 + at i v + (if i == 0 then tree (d - 1) v else 0))


report : () -> ()
report _ =
    all [ show "deep" (%s 7777777 (vec 3)) ]


main"""


def depth(a, work):
    """how deep a recursion with a loop at each level gets before the stack ends, with the pass and without: equal within 2%.
    near: a guarded loop of its own at each level; tree: the loop itself calls the recursion, so it must have no fast loop"""
    bad, base = [], open(os.path.join(HERE, "cases", "A1Accept.fmn")).read()
    for shape, loops in (("near", 1), ("tree", 0)):
        src = re.sub(r"\n\nreport : .*?\n\n\nmain", lambda _: DEPTH % shape, base, count=1, flags=re.S)
        cs = []
        for tag, env in (("on", {}), ("off", OFF)):
            d, rc, msg = R.compile_c(a.elm, a.elm_home, work, "depth-" + shape, tag, src, env)
            if rc: return ["depth: " + msg[-900:]]
            c = read(d); assert "INT64_C(7777777)" in c
            at = code(c)
            open(os.path.join(d, "deep.c"), "w").write(c[:at] + "#include <stdlib.h>\n" + c[at:].replace("INT64_C(7777777)", '((int64_t)atoll(getenv("DEPTH")))')); cs.append((d, c))
        n = len(BRANCH.findall(cs[0][1]))
        if n != loops: bad.append("depth %s: %d fast loops, expected %d" % (shape, n, loops))
        if bare(cs[0][1]) == cs[0][1] and cs[0][1] == cs[1][1]: continue
        for cc, flags in (("gcc", ["-O0"]), ("tcc", [])):
            got = []
            for d, _ in cs:
                subprocess.run(R.cap(120) + [cc, "-std=gnu99", "-w", "-DFMN_STACK_MB=8"] + flags + ["deep.c", "-o", "deep-" + cc, "-lm", "-lpthread"], cwd=d, check=True)
                lo, hi = 10, 4000000
                while hi - lo > max(1, lo // 100):
                    mid = (lo + hi) // 2
                    if execute(d, "deep-" + cc, {"DEPTH": str(mid)}).returncode == 0: lo = mid
                    else: hi = mid
                got.append(lo)
            print("     depth %s %s: %d with the pass, %d without" % (shape, cc, *got), flush=True)
            if abs(got[0] - got[1]) > max(2, got[1] // 50): bad.append("depth %s %s: %s" % (shape, cc, got))
    return bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--only", default=""); ap.add_argument("--gen", default="")
    for f in ("--wasm", "--mt", "--depth", "--keep", "--no-faults"): ap.add_argument(f, action="store_true")
    a = ap.parse_args()
    work = tempfile.mkdtemp(prefix="strideguard-")
    names = ["Bounds"] + sorted(f[:-4] for f in os.listdir(os.path.join(HERE, "cases")) if f.endswith(".fmn"))
    if a.only: names = [n for n in names if n in a.only.split(",")]
    lo, hi = map(int, a.gen.split("..")) if a.gen else (0, 0)
    fails = loops = calls = faults = 0
    for name in names + ["Gen%d" % s for s in range(lo, hi)]:
        try:
            if name == "Bounds":
                src, lines, fast = bounds.program()
                bad, n, t, k = check(a, work, name, src, lines, fast)
                if not bad:
                    more, how = dropped(work, name, fast); bad += more
                    print("     " + ", ".join(how))
            elif name.startswith("Gen"): bad, n, t, k = check(a, work, name, tailgen.program(int(name[3:])))
            else:
                src = open(os.path.join(HERE, "cases", name + ".fmn")).read()
                bad, n, t, k = check(a, work, name, src, faults=not a.no_faults and "-- FAULTS no" not in src)
        except RuntimeError as e: bad, n, t, k = [str(e)], 0, 0, 0
        loops += n; calls += t; faults += k; fails += bool(bad)
        print(("FAIL %-10s " % name + "; ".join(bad)) if bad else "ok   %-10s %d fast loops, taken %d times%s" % (name, n, t, ", %d faults rejected" % k if k else ""), flush=True)
        if not a.keep:
            for t in ("on", "off", "norc", "wasm"): shutil.rmtree(os.path.join(work, name + "-" + t), ignore_errors=True)
    if a.mt:
        bad, runs = threads(a, work); fails += bool(bad)
        print("FAIL mt " + "; ".join(bad) if bad else "ok   mt         %d runs with FMN_WORKERS 0 and 4" % runs, flush=True)
    if a.depth:
        bad = depth(a, work); fails += bool(bad)
        print("FAIL depth " + "; ".join(bad) if bad else "ok   depth", flush=True)
    print("strideguard: %d programs, %d failed, %d fast loops taken %d times, %d faults rejected" % (len(names) + hi - lo, fails, loops, calls, faults))
    if a.keep: print("kept " + work)
    else: shutil.rmtree(work, ignore_errors=True)
    sys.exit(1 if fails else 0)


if __name__ == "__main__": main()
