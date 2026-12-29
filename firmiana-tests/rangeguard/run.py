#!/usr/bin/env python3
"""run.py -- RANGE-3 (Firmiana.Mono.RangeGuard, Firmiana.Mono.RangeGuardCheck): the bounds tests of a loop over a range, made once before it.

For each case in cases/*.fmn (a Main module; comment lines `-- EXPECT <counter> <n>`: the exact value of that FIRMIANA_KNOWN_STATS counter,
every "range-guard.." counter that is not named must be absent; `-- TAKEN <n>`: how many calls must go over to a fast loop, counted by
hand or by a model; `-- FAULTS no`: many loops of the same form, no faults):
  * built with the pass and with FIRMIANA_NO_RANGEGUARD=1, both with gcc -DFMN_CHECK (an index out of range aborts, in the fast loop too)
    -DFMN_DROP_ALL -DFMN_STATS and ASan + UBSan, and with clang -O2; also --no-rc with the pass: all outputs must be equal;
  * the counts of the two checked runs (allocations, dups, drops, updates in place, copies: the FMN_STATS lines) must be equal;
  * the C differs from that without the pass only by the fast loops and their conditions;
  * every fault FIRMIANA_RC_MUTATE=gN (a wrong claim, or a body changed under a right one) must be rejected by "range guard check:".
  * expected/NAME.out, where there is one (elm/NAME.elm is the same program in plain Elm, built with Elm 0.19.3): the output is Elm's.
TAKEN is counted in the first binary by a patch of the branch to it. Programs run under systemd-run (memcap rule).

  python3 firmiana-tests/rangeguard/run.py --elm BIN [--elm-home DIR] [--only G1Edges,R1Push] [--keep]
Exit status 1 when a check fails.
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile
os.environ["FMN_STRICT_CHECKS"] = "1"      # CHECK-FALLBACK: a program that a checker refuses is an error

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..")); import safepath  # noqa: E402
SAFE = safepath.safe()
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "--", "timeout", "120"]
SAN = ["-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g", "-DFMN_NO_POOL", "-Wno-maybe-uninitialized",
       "-DFMN_CHECK", "-DFMN_DROP_ALL", "-DFMN_STATS"]
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}
SWITCHES = ("FIRMIANA_NO_RANGEGUARD", "FIRMIANA_RC_MUTATE", "FIRMIANA_NO_HOIST", "FIRMIANA_HOIST_DISPATCH", "FIRMIANA_KNOWN_STATS")
MARK = '#include <stdio.h>\nstatic long rg_taken;\n__attribute__((destructor)) static void rg_report(void) { fprintf(stderr, "TAKEN %ld\\n", rg_taken); }\n'


def compile_c(elm, home, work, name, tag, env_extra=None, flags=()):
    d = os.path.join(work, name + "-" + tag)
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(os.path.join(d, "src"))
    shutil.copy(os.path.join(HERE, "cases", name + ".fmn"), os.path.join(d, "src", "Main.fmn"))
    with open(os.path.join(d, "elm.json"), "w") as fh: json.dump(ELM_JSON, fh)
    env = dict(os.environ, ELM_HOME=home, SAFE_TIMEOUT="300")
    for s in SWITCHES: env.pop(s, None)
    env.update(env_extra or {})
    p = subprocess.run([SAFE, elm, "make", "src/Main.fmn", "--output=main.c"] + list(flags), cwd=d, env=env, capture_output=True, text=True)
    return d, p.returncode, p.stdout + p.stderr


def build_run(d, cc, flags, taken=False):
    src = open(os.path.join(d, "main.c")).read()
    if taken: src = MARK + re.sub(r"^  if \(__builtin_expect\(rg_fast, 1\)\) \{", "  if (rg_fast && ++rg_taken) {", src, flags=re.M)
    f = "run_" + cc
    open(os.path.join(d, f + ".c"), "w").write(src)
    p = subprocess.run([cc, "-std=c99", "-O2", "-ffp-contract=off"] + flags + [f + ".c", "-o", f, "-lm", "-lpthread"], cwd=d, capture_output=True, text=True)
    if p.returncode != 0: return None, "%s failed: %s" % (cc, p.stderr[-800:])
    return subprocess.run(CAP + ["./" + f], cwd=d, capture_output=True, text=True, env=dict(os.environ, ASAN_OPTIONS="detect_leaks=1")), None


def without_guards(c):
    """the C without the fast loops and their conditions, the numbers of the temporaries taken out"""
    c = re.sub(r"^  if \(__builtin_expect\(rg_fast, 1\)\) \{  /\* range guard: [^\n]*\n.*?^  \}\n", "", c, flags=re.M | re.S)
    c = re.sub(r"^  int64_t rg_x = [^\n]*\n  int rg_fast = [^\n]*\n", "", c, flags=re.M)
    return re.sub(r"(?<=[a-z_])\d+\b", "", c)


def stats(err):
    return [l for l in err.splitlines() if not l.startswith("TAKEN") and "ms" not in l.split()]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", default=None)
    ap.add_argument("--only", default="")
    ap.add_argument("--keep", action="store_true")
    a = ap.parse_args()
    elm = os.path.abspath(a.elm)
    work = tempfile.mkdtemp(prefix="rangeguard-")
    home = os.path.abspath(a.elm_home) if a.elm_home else os.path.join(work, "home")
    if not a.elm_home:
        root = HERE
        while not os.path.isdir(os.path.join(root, "elm-home-difftest")) and root != "/": root = os.path.dirname(root)
        shutil.copytree(os.path.join(root, "elm-home-difftest", "0.19.3"), os.path.join(home, "0.19.3"))
    names = sorted(f[:-4] for f in os.listdir(os.path.join(HERE, "cases")) if f.endswith(".fmn"))
    if a.only: names = [n for n in names if n in a.only.split(",")]
    fails = faults = 0
    for name in names:
        src = open(os.path.join(HERE, "cases", name + ".fmn")).read()
        want = {k: int(n) for k, n in re.findall(r"^-- EXPECT (\S+) (\d+)$", src, re.M) if int(n)}
        bad = []
        don, r1, m1 = compile_c(elm, home, work, name, "on", {"FIRMIANA_KNOWN_STATS": "1"})
        doff, r2, m2 = compile_c(elm, home, work, name, "off", {"FIRMIANA_NO_RANGEGUARD": "1"})
        dno, r3, m3 = compile_c(elm, home, work, name, "norc", None, ["--no-rc"])
        if r1 or r2 or r3:
            print("FAIL %-14s compile: %s" % (name, (m1 if r1 else m2 if r2 else m3)[-900:])); fails += 1; continue
        got = {k: int(n) for k, n in re.findall(r'\("(range-guard[^"]*)",(\d+)\)', m1)}
        if got != want: bad.append("counters %s, expected %s" % (got, want))
        con, coff = (open(os.path.join(d, "main.c")).read() for d in (don, doff))
        if len(re.findall(r"^  if \(__builtin_expect\(rg_fast, 1\)\) \{  /\* range guard: ", con, re.M)) != got.get("range-guard", 0): bad.append("the number of fast loops in the C")
        if "rg_x" in coff or "rg_x" in open(os.path.join(dno, "main.c")).read(): bad.append("a guard where the pass is off")
        if without_guards(con) != without_guards(coff): bad.append("the C differs outside the fast loops")
        runs = [build_run(don, "gcc", SAN, True), build_run(doff, "gcc", SAN), build_run(don, "clang", []), build_run(dno, "gcc", [])]
        errs = [e for _, e in runs if e]
        if errs: print("FAIL %-14s %s" % (name, errs[0])); fails += 1; continue
        on, off, clang, norc = [p for p, _ in runs]
        for what, p in (("on", on), ("off", off), ("clang", clang), ("no-rc", norc)):
            if p.returncode != 0: bad.append("%s: exit %d: %s" % (what, p.returncode, p.stderr[-400:]))
            if p.stdout != off.stdout or not p.stdout.strip(): bad.append("%s: output differs:\n  %s\n  %s" % (what, p.stdout.strip()[:400], off.stdout.strip()[:400]))
        gold = os.path.join(HERE, "expected", name + ".out")      # the output of elm/NAME.elm, the same program in plain Elm, by Elm 0.19.3
        if os.path.exists(gold) and off.stdout != open(gold).read(): bad.append("output differs from Elm's:\n  %s\n  %s" % (off.stdout.strip()[:400], open(gold).read().strip()[:400]))
        for p in (on, off):
            if " 0 bad, 0 live" not in p.stderr: bad.append("FMN_DROP_ALL: " + p.stderr[-300:])
        if stats(on.stderr) != stats(off.stderr) or len(stats(on.stderr)) < 2: bad.append("the counts differ:\n  %s\n  %s" % (stats(on.stderr), stats(off.stderr)))
        taken = int(re.search(r"^TAKEN (\d+)", on.stderr, re.M).group(1)) if "TAKEN" in on.stderr else -1
        m = re.search(r"^-- TAKEN (\d+)$", src, re.M)
        if m and int(m.group(1)) != taken: bad.append("%d calls went over to a fast loop, expected %s" % (taken, m.group(1)))
        if not m: bad.append("no TAKEN line (%d)" % taken)
        k, missed = 0, []
        while k < 2000 and "-- FAULTS no" not in src and got.get("range-guard"):
            d, rc, msg = compile_c(elm, home, work, name, "g", {"FIRMIANA_RC_MUTATE": "g%d" % k})
            if "there is no range guard fault number" in msg: break
            if rc == 0 or "range guard check:" not in msg: missed.append(k)
            k += 1
        faults += k
        if missed: bad.append("faults not rejected: %s" % missed)
        if bad: print("FAIL %-14s %s" % (name, "; ".join(bad))); fails += 1
        else: print("ok   %-14s %s; %d calls fast; %d faults rejected" % (name, " ".join("%s %d" % e for e in sorted(want.items())), taken, k))
        sys.stdout.flush()
    print("rangeguard: %d cases, %d failed, %d faults rejected" % (len(names), fails, faults))
    if a.keep: print("kept " + work)
    else: shutil.rmtree(work, ignore_errors=True)
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
