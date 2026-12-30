#!/usr/bin/env python3
"""PERF-borrow: the path rule of the borrow inference (Firmiana.Mono.BorrowPath, docs/notes/PERF-BORROW.md).

  python3 firmiana-tests/borrowpath/run.py --elm B --elm-home H [--only Borrow,Interp,Deep,Through] [--regen --elm-ref bin/elm0193]

  - Borrow, Interp: the output of --rc C (gcc -O2; gcc ASan+UBSan without the pool; FMN_DROP_ALL) and of --no-rc C equals Elm's
    (expected/), 0 objects live at the end; with FIRMIANA_NO_BORROW_PATH=1 too, and that C owns the dictionary of `Dict.get`, which the C
    with the rule borrows;
  - Deep: ten million steps of functions that call each other in tail position, in an 8 MB stack (-DFMN_NO_BIG_STACK), gcc and clang at
    -O2: exit 0 and the expected output (Elm's own code overflows; expected/Deep.out is Elm's output for 1000 steps, which is the same);
    Through: the same through a function value (gcc only, see the program). Without the test of the tail calls of the group
    (FIRMIANA_BORROW_MUTATE=tail) both must run out of stack.

The counters are in firmiana-tests/fbip_check.py (path-*), the threads in firmiana-tests/t1c3/src/T1c3Dict.fmn, the checker's fault in
rccheck_faults.py (FIRMIANA_RC_MUTATE=dK), the random shapes in libshape.path_shape (rcfuzz). Last line: `borrowpath: N ok, M failures`."""
import argparse, os, re, shutil, subprocess, sys, tempfile
os.environ["FMN_STRICT_CHECKS"] = "1"      # CHECK-FALLBACK: a program that a checker refuses is an error

HERE = os.path.dirname(os.path.abspath(__file__))
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "--", "timeout", "300"]
CC = ["-std=gnu99", "-w", "-ffp-contract=off", "-DFMN_STATS"]
SAN = ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL"]
NAMES = ["Borrow", "Interp", "Deep", "Through"]
DEEP = {"Deep": ("gcc", "clang"), "Through": ("gcc",)}


def run(cmd, **kw):
    p = subprocess.run(CAP + cmd, capture_output=True, text=True, errors="replace", **kw)
    return p.returncode, p.stdout, p.stderr


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--only")
    ap.add_argument("--regen", action="store_true"); ap.add_argument("--elm-ref")
    a = ap.parse_args()
    names = [n for n in NAMES if not a.only or n in a.only.split(",")]
    env = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_BORROW") and k != "FIRMIANA_NO_BORROW_PATH"}
    env["ELM_HOME"] = os.path.abspath(a.elm_home)
    tmp = tempfile.mkdtemp(prefix="borrowpath-", dir=os.environ.get("TMPDIR") or os.environ.get("CLAUDE_CODE_TMPDIR"))
    proj = os.path.join(tmp, "p"); shutil.copytree(HERE, proj, ignore=shutil.ignore_patterns("elm-stuff", "expected"))
    count = {"ok": 0, "bad": 0}

    def report(ok, what, detail=""):
        count["ok" if ok else "bad"] += 1
        print(("ok   " if ok else "FAIL ") + what + ("" if ok else "  " + detail.replace("\n", " | ")[-500:]), flush=True)

    def compile_c(name, tag, flag="--rc", **more):
        out = "%s-%s.c" % (name, tag)
        rc, so, se = run([os.path.abspath(a.elm), "make", "src/%s.elm" % name, "--output=" + out, flag], cwd=proj, env=dict(env, **more))
        if rc: report(False, "%s %s compiles" % (name, tag), so + se); return None
        return out

    def execute(c, what, want, flags, cc="gcc", live=True, stack=None):
        exe = os.path.join(tmp, "x")
        rc, so, se = run([cc] + CC + flags + [c, "-o", exe, "-lm", "-lpthread"], cwd=proj)
        if rc: return report(False, what + " builds", se)
        cmd = ["sh", "-c", "ulimit -s %d; exec %s" % (stack, exe)] if stack else [exe]
        rc, so, se = run(cmd, cwd=proj, env=dict(env, ASAN_OPTIONS="detect_leaks=1"))
        if want is None: return report(rc != 0 and not so.strip().endswith("]"), what + ": runs out of stack", "exit %d %s" % (rc, so))
        ok = rc == 0 and so == want and (not live or " live 0 " in se)
        if "-DFMN_DROP_ALL" in flags: ok = ok and re.search(r"FMN_DROP_ALL: \d+ objects checked, 0 bad, 0 live after the free", se) is not None
        report(ok, what, "exit %d %s" % (rc, so[-200:] + se[-300:]))

    for name in names:
        path = os.path.join(HERE, "expected", name + ".out")
        if a.regen and name not in DEEP:
            rc, so, se = run([os.path.abspath(a.elm_ref), "make", "src/%s.elm" % name, "--output=x.js"], cwd=proj, env=env)
            rc, so, se = run(["node", "-e", "require('./x.js').Elm.%s.init()" % name], cwd=proj)
            open(path, "w").write("".join(l for l in so.splitlines(True) if not l.startswith("Compiled in DEV mode")))
        want = open(path).read()
        new = compile_c(name, "new")
        if not new: continue
        if name in DEEP:
            for cc in DEEP[name]:
                if shutil.which(cc): execute(new, "%s %s: 10 million steps in 8 MB" % (name, cc), want, ["-O2", "-DFMN_NO_BIG_STACK"], cc, stack=8192)
            # INTEG-28: since REUSE-2 2b the reuse rule (Firmiana.Mono.Borrow.reuseRule, on by default) owns the chain parameter of these
            # functions by itself (a case on it is a reuse candidate), so the path rule's tail call test has nothing left to do and the
            # mutation was dead (same C, no overflow). The path rule alone is what is tested here: FIRMIANA_BORROW_REUSE=0 for both builds.
            alone = compile_c(name, "reuse0", FIRMIANA_BORROW_REUSE="0")
            if alone and shutil.which("gcc"): execute(alone, "%s gcc, path rule alone (FIRMIANA_BORROW_REUSE=0): 10 million steps in 8 MB" % name, want, ["-O2", "-DFMN_NO_BIG_STACK"], "gcc", stack=8192)
            bad = compile_c(name, "mutated", FIRMIANA_BORROW_MUTATE="tail", FIRMIANA_BORROW_REUSE="0")
            if bad: execute(bad, name + " without the group's tail call test", None, ["-O2", "-DFMN_NO_BIG_STACK"], stack=8192)
            continue
        off = compile_c(name, "off", FIRMIANA_NO_BORROW_PATH="1")
        norc = compile_c(name, "norc", flag="--no-rc")
        for c, tag in ((new, "path rule"), (off, "FIRMIANA_NO_BORROW_PATH=1")):
            if not c: continue
            for what, flags in (("O2", ["-O2"]), ("ASan+UBSan", SAN), ("drop all", ["-O1", "-DFMN_DROP_ALL"])):
                execute(c, "%s, %s, %s = Elm, live 0" % (name, tag, what), want, flags)
        if norc: execute(norc, "%s, --no-rc = Elm" % name, want, ["-O2"], live=False)
        if off:
            gets = [re.findall(r"^/\* c\d+ elm/core:Dict\.get(?:~unbox)? +key: [^\n]*?(borrowed: [^*\n]*)?\*/", open(os.path.join(proj, c)).read(), re.M) for c in (new, off)]
            lent = [sum("dict" in g.replace("targetKey", "") for g in gs) for gs in gets]
            report(len(gets[0]) > 0 and lent[0] == len(gets[0]) and lent[1] < lent[0],
                   "%s: every Dict.get borrows its dictionary, not so with the switch" % name, "%s of %d and %s" % (lent[0], len(gets[0]), lent[1]))
    shutil.rmtree(tmp, ignore_errors=True)
    print("borrowpath: %d ok, %d failures" % (count["ok"], count["bad"]))
    return 1 if count["bad"] else 0


if __name__ == "__main__":
    sys.exit(main())
