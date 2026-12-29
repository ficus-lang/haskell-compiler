#!/usr/bin/env python3
"""run.py -- HOIST-1 (Firmiana.Mono.Hoist, Firmiana.Mono.HoistCheck): the uniqueness test lifted out of vector loops.

For each case in cases/*.fmn (a Main module; `-- EXPECT <function> <what>` lines say what the C of Main.<function> must show;
`-- EXPECT-COPY` and `-- EXPECT-DISPATCH` lines hold only in that mode):
  hoisted   a clone of the function tests its vector once at entry (`fmn_vector_own`, or with --dispatch to its unique clone)
  unique    there is a unique clone of the function: a second C function for it, without a test at entry
  fresh     the function updates a vector it made without a test
  checked   (refused) no clone of the function has a test at entry or an update without a test
then the program is built with -DFMN_CHECK (an update without a test aborts if its vector is shared), -DFMN_DROP_ALL (every object
freed at exit: "0 bad, 0 live") and -DFMN_STATS, with --san also -fsanitize=address,undefined, and run; its output must equal that of
the same program compiled with FIRMIANA_NO_HOIST=1 (or by --ref BIN), and so must its count of vector copies (vec_copy, HOIST-1b). Then the faults FIRMIANA_RC_MUTATE=hN of every case (the claims
broken on purpose, Firmiana.Mono.HoistCheck.hoistMutate) must each be rejected by the checker.
Programs run under `systemd-run --user --scope -p MemoryMax=4G -p MemorySwapMax=0` (memcap rule).

  python3 firmiana-tests/hoist1/run.py --elm BIN [--ref BIN] [--elm-home DIR] [--san] [--dispatch] [--only A1Fill,R2Closure] [--cases DIR]
--dispatch: FIRMIANA_HOIST_DISPATCH=1 (the loop dispatches to its unique clone instead of copying a shared vector at entry).
Exit status 1 when a check fails.
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile
os.environ["FMN_STRICT_CHECKS"] = "1"      # CHECK-FALLBACK: a program that a checker refuses is an error

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..")); import safepath  # noqa: E402
SAFE = safepath.safe()
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]
SAN = ["-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g", "-DFMN_NO_POOL", "-Wno-maybe-uninitialized"]
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}


def project(work, name, tag):
    d = os.path.join(work, name + "-" + tag)
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(os.path.join(d, "src"))
    shutil.copy(os.path.join(CASES[0], name + ".fmn"), os.path.join(d, "src", "Main.fmn"))
    with open(os.path.join(d, "elm.json"), "w") as fh: json.dump(ELM_JSON, fh)
    return d


ENTRY = re.compile(r"= fmn_vector_own\(|^  if \(v_\w+->rc == 1( && v_\w+->rc == 1)*\) return f\d+_", re.M)
COPY = {}
CASES = [os.path.join(HERE, "cases")]      # ITER-c: --cases DIR (firmiana-tests/iterhoist/cases)


def compile_c(elm, home, d, extra_env=None):
    env = dict(os.environ, ELM_HOME=home, SAFE_TIMEOUT="300")
    env.pop("FIRMIANA_NO_HOIST", None); env.pop("FIRMIANA_RC_MUTATE", None); env.pop("FIRMIANA_HOIST_DISPATCH", None)
    env.update(COPY)
    env.update(extra_env or {})
    p = subprocess.run([SAFE, elm, "make", "src/Main.fmn", "--output=main.c"], cwd=d, env=env, capture_output=True, text=True)
    return p.returncode, p.stdout + p.stderr


def functions(c, name):
    """the bodies of the C functions of the clones of Main.<name> (ITER-c: or of Module.name, a function of another module)"""
    out = []
    qualified = name if "." in name else "Main." + name
    for m in re.finditer(r"^/\* c\d+ author/project:%s  [^\n]*\*/\n(static [^\n]*\{\n.*?^\}\n)" % re.escape(qualified), c, re.M | re.S):
        out.append(m.group(1))
    return out


def check_c(c, expects):
    bad = []
    for fn, what in expects:
        bodies = functions(c, fn)
        own = [b for b in bodies if ENTRY.search(b)]
        known = [b for b in bodies if "FMN_CHECK_UNIQUE(" in b]
        if not bodies:
            bad.append("%s: no C function" % fn)
        elif what == "hoisted" and not own:
            bad.append("%s: no test at entry" % fn)
        elif what == "unique" and not (len(bodies) >= 2 and [b for b in bodies if not ENTRY.search(b)]):
            bad.append("%s: no unique clone" % fn)
        elif what == "fresh" and not known:
            bad.append("%s: no update without a test" % fn)
        elif what == "checked" and (own or known):
            bad.append("%s: claimed unique (%d at entry, %d without a test), expected refused" % (fn, len(own), len(known)))
    return bad


def build_run(d, san):
    flags = ["-DFMN_CHECK", "-DFMN_DROP_ALL", "-DFMN_STATS"] + (SAN if san else [])
    p = subprocess.run(["gcc", "-std=c99", "-O2", "-ffp-contract=off"] + flags + ["main.c", "-o", "main", "-lm", "-lpthread"],
                       cwd=d, capture_output=True, text=True)
    if p.returncode != 0: return None, "gcc failed: " + p.stderr[-800:]
    env = dict(os.environ, ASAN_OPTIONS="detect_leaks=1")
    p = subprocess.run(CAP + ["./main"], cwd=d, capture_output=True, text=True, env=env, timeout=300)
    return p, None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--ref", default=None)
    ap.add_argument("--elm-home", default=None)
    ap.add_argument("--san", action="store_true")
    ap.add_argument("--only", default="")
    ap.add_argument("--keep", action="store_true")
    ap.add_argument("--dispatch", action="store_true")
    ap.add_argument("--cases", default=CASES[0])
    a = ap.parse_args()
    if a.dispatch: COPY["FIRMIANA_HOIST_DISPATCH"] = "1"
    CASES[0] = os.path.abspath(a.cases)
    elm = os.path.abspath(a.elm)
    ref = os.path.abspath(a.ref) if a.ref else None
    work = tempfile.mkdtemp(prefix="hoist1-")
    home = a.elm_home or os.path.join(work, "home")
    if not a.elm_home:
        root = HERE
        while not os.path.isdir(os.path.join(root, "elm-home-difftest")) and root != "/": root = os.path.dirname(root)
        shutil.copytree(os.path.join(root, "elm-home-difftest", "0.19.3"), os.path.join(home, "0.19.3"))
    names = sorted(f[:-4] for f in os.listdir(CASES[0]) if f.endswith(".fmn"))
    if a.only: names = [n for n in names if n in a.only.split(",")]
    fails = 0; faults_total = 0
    for name in names:
        src = open(os.path.join(CASES[0], name + ".fmn")).read()
        mode = "DISPATCH" if a.dispatch else "COPY"
        expects = [(f, w) for m, f, w in re.findall(r"^-- EXPECT(?:-(COPY|DISPATCH))? ([\w.]+) (hoisted|unique|fresh|checked)$", src, re.M)
                   if m in ("", mode)]
        d = project(work, name, "new")
        rc, msg = compile_c(elm, home, d)
        if rc != 0: print("FAIL %-14s compile: %s" % (name, msg[-600:])); fails += 1; continue
        c = open(os.path.join(d, "main.c")).read()
        bad = check_c(c, expects)
        dr = project(work, name, "ref")
        rc, msg = compile_c(ref or elm, home, dr, None if ref else {"FIRMIANA_NO_HOIST": "1"})
        if rc != 0: print("FAIL %-14s reference compile: %s" % (name, msg[-600:])); fails += 1; continue
        cref = open(os.path.join(dr, "main.c")).read()
        if ENTRY.search(cref): bad.append("the reference has a test at entry")
        p, err = build_run(d, a.san)
        pr, errr = build_run(dr, a.san)
        if err or errr: print("FAIL %-14s %s" % (name, err or errr)); fails += 1; continue
        if p.returncode != 0: bad.append("exit %d: %s" % (p.returncode, p.stderr[-400:]))
        if " 0 bad, 0 live" not in p.stderr: bad.append("FMN_DROP_ALL: " + p.stderr[-300:])
        if p.stdout != pr.stdout: bad.append("output differs from the reference:\n  %s\n  %s" % (p.stdout.strip()[:300], pr.stdout.strip()[:300]))
        # the faults: each must be rejected by the checker
        k = 0; missed = []
        while True:
            df = project(work, name, "h%d" % k)
            rc, msg = compile_c(elm, home, df, {"FIRMIANA_RC_MUTATE": "h%d" % k})
            shutil.rmtree(df, ignore_errors=True)
            if "there is no hoist fault number" in msg: break
            if rc == 0 or "hoist check:" not in msg: missed.append(k)
            k += 1
            if k > 200: break
        faults_total += k
        if missed: bad.append("faults not rejected: %s" % missed)
        stats = (re.findall(r"inplace (\d+) copied (\d+) .*vec_copy (\d+)", p.stderr) or [None])[-1]
        rstats = (re.findall(r"inplace (\d+) copied (\d+) .*vec_copy (\d+)", pr.stderr) or [None])[-1]
        # HOIST-1b: the copy at entry copies only what the first update would have copied: as many copies as the reference
        if stats and rstats and stats[2] != rstats[2]: bad.append("vec_copy %s, the reference %s" % (stats[2], rstats[2]))
        if bad:
            print("FAIL %-14s %s" % (name, "; ".join(bad))); fails += 1
        else:
            print("ok   %-14s %s; %d faults rejected; inplace %s vec_copy %s; %s" % (
                name, ", ".join("%s %s" % e for e in expects), k, stats[0] if stats else "?", stats[2] if stats else "?",
                p.stdout.strip().replace("\n", " | ")[:160]))
    print("hoist1: %d cases, %d failed, %d faults rejected%s%s" % (len(names), fails, faults_total, " (sanitizers)" if a.san else "",
                                                                 " (dispatch)" if a.dispatch else ""))
    if not a.keep: shutil.rmtree(work, ignore_errors=True)
    else: print("kept " + work)
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
