#!/usr/bin/env python3
"""T1c-2 (docs/notes/T1C-2.md): the crossings of Concurrent in MT programs, FMN_WORKERS=0.

A program that reaches Concurrent.spawn or spawnWith is now compiled as an MT program (Firmiana.Mono.MtSelect); FIRMIANA_MT=0 forces the ST
text. Every case (the ten of firmiana-tests/t1a and the cases of src/ here) is compiled both ways, --rc and --no-rc, and:
  - the MT C starts with `#define FMN_MT 1`, the ST C does not;
  - --rc: O2, ASan+UBSan (no pool), FMN_CHECK (the owner check of runtime/fmn_mt_owner.h), DROP_ALL (O1) and, MT only, ThreadSanitizer
    (gcc): the stdout and exit code of MT equal ST's (and t1a's expected file), FMN_STATS live 0 and the same `concurrent:` line and
    vec_copy/inplace counts as ST; the MT FMN_CHECK build prints `FMN_CHECK owner: checks N faults 0`; TSan reports nothing;
  - --no-rc: O2, MT = ST;
  - when tcc is there, the MT C built by tcc (one thread, fmn_mt_base.h's stand-ins for the atomics) = ST, live 0 under --rc;
  - seeds 1..10 (FMN_SCHED_SEED) on the O2 builds: MT = ST for every seed (the same scheduler, so the same order);
  - the owner check's own test (-DFMN_MT_OWN_SELFTEST: deliveries left in the sender's domain) must find faults in T1aMailbox;
  - the cases of src/ here: the JavaScript reference (node, effects2/ref/run.js) = the C output;
  - the cases of WIDE_NAMES (INTEG-41): the MT builds again with two worker threads (FMN_WORKERS=2, no FMN_TIME, which forces none):
    output = ST's, live 0, owner faults 0, ThreadSanitizer 0 reports (all the other runs have one thread);
  - identity (T1-D12): the ST C (FIRMIANA_MT=0) of every case, and the C of the programs without spawn (effects3, e2review, lazy1), equal
    the reference binary's, --rc and --no-rc.
Compiled programs run under the memory cap (systemd-run, MemoryMax=4G).

  python3 firmiana-tests/t1c2/run.py --elm B --ref bin/elmficINTEG6 --elm-home H [--only a,b] [--no-identity] [--no-tsan]"""
import argparse, glob, os, re, shutil, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__))
TESTS_DIR = os.path.dirname(HERE)
T1A = os.path.join(TESTS_DIR, "t1a")
RT = os.path.join(TESTS_DIR, "..", "targets", "c")
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]
SAN = ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL"]
ENV = {"FMN_TIME": "1700000000000", "TZ": "UTC"}
T1A_NAMES = ["T1aOrder", "T1aMailbox", "T1aKill", "T1aFailed", "T1aDeadlock", "T1aMany", "T1aChannel", "T1aChanDrop", "T1aWithin", "T1aOwner"]
OWN_NAMES = sorted(os.path.basename(f)[:-4] for f in glob.glob(os.path.join(HERE, "src", "*.fmn")))
CRASH = {"T1aOwner": (1, "Concurrent.receive: the mailbox belongs to another process")}
WIDE_NAMES = ["T1c2Wide"]      # INTEG-41: objects of more than 255 references cross to another thread and back
RUNJS = os.path.join(TESTS_DIR, "effects2", "ref", "run.js")
IDENTITY_DIRS = ["effects3", "e2review", "lazy1"]
SEEDS = range(1, 11)
TCC = shutil.which("tcc")      # T1c-2: tcc builds an MT program on one thread (fmn_mt_base.h)


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, **kw)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--ref"); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--only"); ap.add_argument("--no-identity", action="store_true"); ap.add_argument("--no-tsan", action="store_true")
    ap.add_argument("--identity-only", action="store_true")
    a = ap.parse_args()
    elm = os.path.abspath(a.elm)
    names = [n for n in T1A_NAMES + OWN_NAMES if not a.only or n in a.only.split(",")]
    tmp = tempfile.mkdtemp(dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    proj = os.path.join(tmp, "p"); os.makedirs(proj)
    shutil.copy(os.path.join(T1A, "elm.json"), proj); shutil.copytree(os.path.join(T1A, "src"), os.path.join(proj, "src"))
    for f in glob.glob(os.path.join(HERE, "src", "*.fmn")): shutil.copy(f, os.path.join(proj, "src"))
    bad = 0
    totals = {"checks": 0, "faults": 0, "tsan": 0, "builds": 0}

    def report(ok, what, detail=""):
        nonlocal bad
        print(("ok   " if ok else "FAIL ") + what + ("" if ok else "  " + detail)); bad += 0 if ok else 1
        sys.stdout.flush()

    adapt = [None]     # set by the identity part (oldnames)
    def compile_c(n, flag, mode, out, binary=None, erase=True):
        env = dict(os.environ, ELM_HOME=a.elm_home)
        if not erase: env["FIRMIANA_NO_ERASE"] = env["FIRMIANA_NO_LIFT"] = env["FIRMIANA_NO_CTE"] = env["FIRMIANA_NO_STRIDEGUARD"] = env["FIRMIANA_NO_REUSE_TREES"] = env["FIRMIANA_NO_READORDER"] = env["FIRMIANA_NO_CLORET"] = env["FIRMIANA_NO_INLINEMATCH"] = env["FIRMIANA_NO_KNOWN_CAPS"] = env["FIRMIANA_NO_VOLATILE_LOADS"] = env["FIRMIANA_NO_REUSE_YIELD"] = env["FIRMIANA_NO_REUSE_CALLERS"] = env["FIRMIANA_NO_VOLATILE_ARMS"] = env["FIRMIANA_NO_REUSE_KEEP"] = "1"      # the identity part: ERASE-1 and LIFT-const change the C on purpose
        if not erase: env["FIRMIANA_BORROW_REUSE"] = "0"
        env.pop("FIRMIANA_MT", None)
        if mode == "ST": env["FIRMIANA_MT"] = "0"
        if os.path.exists(out): os.remove(out)
        cwd, src = proj, "src/%s.fmn" % n
        if binary: cwd, src, env = adapt[0](binary, cwd, src, env)
        p = run([binary or elm, "make", src, "--output=" + out, flag], cwd=cwd, env=env)
        return (open(out).read() if p.returncode == 0 and os.path.exists(out) else None), (p.stdout + p.stderr).decode()[-400:]

    def build(c, exe, cf):
        b = run(["gcc", "-std=c99", "-ffp-contract=off", "-w", *cf, "-DFMN_STATS", "-I", RT, c, "-o", exe, "-lm", "-pthread"])
        totals["builds"] += 1
        return b.returncode == 0, b.stderr.decode()[-300:]

    def execute(exe, extra=None, workers=None):
        env = dict(os.environ, **ENV, **(extra or {}))
        if workers is not None:      # FMN_TIME (the virtual clock) runs every domain on one thread
            del env["FMN_TIME"]; env["FMN_WORKERS"] = str(workers)
        r = run(CAP + [exe], env=env, timeout=900)
        return r.returncode, r.stdout.decode(), r.stderr.decode()

    def stat(err, pat):
        m = re.search(pat, err)
        return m.group(1) if m else None

    for n in [] if a.identity_only else names:
        want = open(os.path.join(T1A, "expected", n + ".out")).read() if n in T1A_NAMES else None
        for flag in ("--rc", "--no-rc"):
            cs = {}
            for mode in ("ST", "MT"):
                c = os.path.join(tmp, "%s%s.%s.c" % (n, flag, mode))
                text, msg = compile_c(n, flag, mode, c)
                if text is None: report(False, "%s %s %s compiles" % (n, flag, mode), msg); continue
                cs[mode] = c
                report(("\n#define FMN_MT 1\n" in "\n" + text[:400]) == (mode == "MT"),
                       "%s %s: %s text (FMN_MT %s)" % (n, flag, mode, "defined" if mode == "MT" else "absent"))
            if len(cs) < 2: continue
            kinds = [("O2", ["-O2"]), ("san", SAN), ("check", ["-O1", "-g", "-DFMN_CHECK"]), ("dropall", ["-O1", "-DFMN_DROP_ALL"])] if flag == "--rc" else [("O2", ["-O2"])]
            for tag, cf in kinds:
                res = {}
                for mode in ("ST", "MT"):
                    exe = os.path.join(tmp, "%s%s%s.%s" % (n, flag, tag, mode))
                    ok, err = build(cs[mode], exe, cf)
                    if not ok: report(False, "%s %s %s %s builds" % (n, flag, tag, mode), err); continue
                    res[mode] = (exe,) + execute(exe)
                if len(res) < 2: continue
                (_, sc, so, se), (mexe, mc, mo, me) = res["ST"], res["MT"]
                ok = sc == mc and so == mo and (want is None or so == want)
                why = "ST exit %d, MT exit %d\n--- ST\n%s\n--- MT\n%s\n--- MT stderr\n%s" % (sc, mc, so[-500:], mo[-500:], me[-800:])
                if n in CRASH:
                    ok = ok and mc == CRASH[n][0] and CRASH[n][1] in me
                else:
                    ok = ok and mc == 0
                    if flag == "--rc":
                        ok = ok and stat(me, r"FMN_STATS: allocs \d+ live (\d+)") == "0" and stat(se, r"FMN_STATS: allocs \d+ live (\d+)") == "0"
                        for k in (r"FMN_STATS concurrent: (.*)", r" vec_copy (\d+)", r" inplace (\d+)"):
                            ok = ok and stat(me, k) == stat(se, k)
                    if tag == "dropall": ok = ok and re.search(r"FMN_DROP_ALL: \d+ objects checked, 0 bad, 0 live after the free", me) is not None
                    if tag == "san": ok = ok and "runtime error" not in me and "ERROR: AddressSanitizer" not in me
                if tag == "check" and n not in CRASH:
                    ch, fa = stat(me, r"FMN_CHECK owner: checks (\d+)"), stat(me, r"FMN_CHECK owner: checks \d+ faults (\d+)")
                    ok = ok and fa == "0"
                    if ch: totals["checks"] += int(ch)
                    if fa: totals["faults"] += int(fa)
                    why += "\nowner checks %s faults %s" % (ch, fa)
                report(ok, "%s %s %s: MT = ST%s%s" % (n, flag, tag, " = expected" if want is not None else "",
                                                       ", live 0, stats" if flag == "--rc" and n not in CRASH else "") + (", owner faults 0" if tag == "check" and n not in CRASH else ""), why)
                if tag == "O2" and flag == "--rc" and n not in CRASH:
                    print("info %s crossings (MT): %s" % (n, stat(me, r"FMN_STATS crossings: (.*)")))
                if tag == "O2" and n not in CRASH:
                    diffs = []
                    for s in SEEDS:
                        so_ = execute(res["ST"][0], {"FMN_SCHED_SEED": str(s)})
                        mo_ = execute(res["MT"][0], {"FMN_SCHED_SEED": str(s)})
                        if so_[:2] != mo_[:2] or mo_[0] != 0: diffs.append(s)
                    report(not diffs, "%s %s: seeds %d..%d, MT = ST" % (n, flag, SEEDS[0], SEEDS[-1]), "seeds %s differ" % diffs)
            if TCC and n not in CRASH:
                exe = os.path.join(tmp, n + flag + ".tcc")
                b = run([TCC, "-std=c99", "-DFMN_STATS", "-I", RT, cs["MT"], "-o", exe, "-lm", "-lpthread"])
                st_exe = os.path.join(tmp, "%s%sO2.ST" % (n, flag))
                if b.returncode != 0: report(False, "%s %s tcc builds the MT C" % (n, flag), b.stderr.decode()[-400:])
                elif os.path.exists(st_exe):
                    tc, to, te = execute(exe); sc, so, se = execute(st_exe)
                    ok = tc == sc == 0 and to == so and (flag == "--no-rc" or stat(te, r"FMN_STATS: allocs \d+ live (\d+)") == "0")
                    report(ok, "%s %s: the MT C built by tcc (one thread) = ST%s" % (n, flag, ", live 0" if flag == "--rc" else ""),
                           "exit %d\n%s\n%s" % (tc, to[-400:], te[-400:]))
            if flag == "--rc" and not a.no_tsan and n not in CRASH:
                exe = os.path.join(tmp, n + ".tsan")
                ok, err = build(cs["MT"], exe, ["-O1", "-g", "-fsanitize=thread"])
                if not ok: report(False, "%s TSan builds" % n, err)
                else:
                    code, out, err = execute(exe, {"TSAN_OPTIONS": "halt_on_error=0 exitcode=66"})
                    reports = err.count("WARNING: ThreadSanitizer")
                    totals["tsan"] += reports
                    report(code == 0 and reports == 0 and (want is None or out == want), "%s --rc MT ThreadSanitizer: 0 reports" % n,
                           "exit %d, %d reports\n%s" % (code, reports, err[-1500:]))
            if n in WIDE_NAMES:
                st_exe = os.path.join(tmp, "%s%sO2.ST" % (n, flag))
                want_out = execute(st_exe)[1] if os.path.exists(st_exe) else None
                tags = ["O2", "san", "check", "dropall"] if flag == "--rc" else ["O2"]
                runs = [(t, os.path.join(tmp, "%s%s%s.MT" % (n, flag, t))) for t in tags]
                if flag == "--rc" and not a.no_tsan: runs.append(("tsan", os.path.join(tmp, n + ".tsan")))
                for tag, exe in runs:
                    if want_out is None or not os.path.exists(exe): report(False, "%s %s %s, 2 workers: built" % (n, flag, tag)); continue
                    code, out, err = execute(exe, {"TSAN_OPTIONS": "halt_on_error=0 exitcode=66"}, workers=2)
                    ok = code == 0 and out == want_out
                    if flag == "--rc": ok = ok and stat(err, r"FMN_STATS: allocs \d+ live (\d+)") == "0"
                    if tag == "check":
                        ch, fa = stat(err, r"FMN_CHECK owner: checks (\d+)"), stat(err, r"FMN_CHECK owner: checks \d+ faults (\d+)")
                        ok = ok and fa == "0"
                        if ch: totals["checks"] += int(ch)
                        if fa: totals["faults"] += int(fa)
                    if tag == "dropall": ok = ok and re.search(r"FMN_DROP_ALL: \d+ objects checked, 0 bad, 0 live after the free", err) is not None
                    if tag == "san": ok = ok and "runtime error" not in err and "ERROR: AddressSanitizer" not in err
                    if tag == "tsan":
                        totals["tsan"] += err.count("WARNING: ThreadSanitizer")
                        ok = ok and "WARNING: ThreadSanitizer" not in err
                    report(ok, "%s %s %s, 2 workers: output = ST%s%s" % (n, flag, tag, ", live 0" if flag == "--rc" else "",
                           ", owner faults 0" if tag == "check" else ", 0 TSan reports" if tag == "tsan" else ""),
                           "exit %d\n--- out\n%s\n--- stderr\n%s" % (code, out[-500:], err[-1500:]))
        if n in OWN_NAMES:
            js = os.path.join(tmp, n + ".js")
            p = run([elm, "make", "src/%s.fmn" % n, "--output=" + js], cwd=proj, env=dict(os.environ, ELM_HOME=a.elm_home))
            if p.returncode != 0: report(False, "%s JavaScript compiles" % n, (p.stdout + p.stderr).decode()[-400:])
            else:
                r = run(["node", RUNJS, js, n], env=dict(os.environ, **ENV), timeout=600)
                exe = os.path.join(tmp, "%s--rcO2.MT" % n)
                cout = execute(exe)[1] if os.path.exists(exe) else None
                report(r.returncode == 0 and r.stdout.decode() == cout, "%s JavaScript (node) = C" % n,
                       "--- js\n%s\n--- c\n%s\n%s" % (r.stdout.decode()[-600:], (cout or "")[-600:], r.stderr.decode()[-300:]))

    # the owner check finds what it is made to find
    if "T1aMailbox" in names and not a.identity_only:
        c = os.path.join(tmp, "T1aMailbox--rc.MT.c"); exe = os.path.join(tmp, "selftest")
        ok, err = build(c, exe, ["-O1", "-g", "-DFMN_CHECK", "-DFMN_MT_OWN_SELFTEST"])
        fa = stat(execute(exe)[2], r"FMN_CHECK owner: checks \d+ faults (\d+)") if ok else None
        report(fa is not None and int(fa) > 0, "owner check self-test: deliveries in the sender's domain give %s faults" % fa, err)

    if not a.no_identity and a.ref:
        same = diff = nlisted = 0
        sys.path.insert(0, TESTS_DIR)
        import identity_expect      # T1c-3: the intended differences of the branch (firmiana-tests/identity-expect.txt)
        import runtime_cut          # RT-inline: `* * RUNTIME` in identity-expect.txt
        import cnames               # CS-7: a reference whose names count through the program
        import identity_rules       # INTEG-40C: a refused program is never "identical"
        import oldnames             # INTEG-37: a reference from before the rename
        old_dirs = {}
        def as_ref(b, cwd, src, env):
            """(project, source, variables) as the compiler b reads them"""
            if not oldnames.is_old(b): return cwd, src, env
            if cwd not in old_dirs:
                old_dirs[cwd] = cwd + "-oldnames"
                shutil.copytree(cwd, old_dirs[cwd], ignore=shutil.ignore_patterns("elm-stuff")); oldnames.convert(old_dirs[cwd])
            return old_dirs[cwd], oldnames.back(src), oldnames.old_env(env)
        expect = identity_expect.load()
        adapt[0] = as_ref
        for n in names:
            for flag in ("--rc", "--no-rc"):
                t_new = runtime_cut.cut(compile_c(n, flag, "ST", os.path.join(tmp, "idn.c"), None, False)[0], runtime_cut.label(a.elm))
                t_ref = runtime_cut.cut(compile_c(n, flag, "ST", os.path.join(tmp, "idr.c"), os.path.abspath(a.ref), False)[0], runtime_cut.label(a.ref))
                t_new = oldnames.against(a.ref, t_new)
                if t_new is not None and cnames.same(t_new, t_ref): same += 1
                elif t_new is not None and t_ref is not None and identity_expect.listed(n, flag, expect):
                    nlisted += 1; print("listed %s %s (ST text) (%s)" % (n, flag, identity_expect.listed(n, flag, expect)))
                else: diff += 1; print("DIFF %s %s (ST text)" % (n, flag))
        for d in IDENTITY_DIRS:
            pd = os.path.join(tmp, "id-" + d); shutil.copytree(os.path.join(TESTS_DIR, d), pd, ignore=shutil.ignore_patterns("elm-stuff"))
            identity_rules.give_elm_json(pd)
            for f in sorted(glob.glob(os.path.join(pd, "src", "*.fmn")) + glob.glob(os.path.join(pd, "src", "*.elm"))):
                m = os.path.basename(f)
                for flag in ("--rc", "--no-rc"):
                    texts = []
                    for b in (a.ref, a.elm):
                        o = os.path.join(tmp, "id.c")
                        if os.path.exists(o): os.remove(o)
                        env = dict(os.environ, ELM_HOME=a.elm_home, FIRMIANA_NO_ERASE="1", FIRMIANA_NO_LIFT="1", FIRMIANA_NO_CTE="1", FIRMIANA_NO_STRIDEGUARD="1", FIRMIANA_BORROW_REUSE="0", FIRMIANA_NO_CLORET="1", FIRMIANA_NO_INLINEMATCH="1", FIRMIANA_NO_KNOWN_CAPS="1", FIRMIANA_NO_REUSE_TREES="1", FIRMIANA_NO_READORDER="1", FIRMIANA_NO_VOLATILE_LOADS="1", FIRMIANA_NO_REUSE_YIELD="1", FIRMIANA_NO_REUSE_CALLERS="1", FIRMIANA_NO_VOLATILE_ARMS="1", FIRMIANA_NO_REUSE_KEEP="1"); env.pop("FIRMIANA_MT", None)     # ERASE-1 and LIFT-const change the C on purpose
                        cwd, src, env = as_ref(b, pd, "src/" + m, env) if b == a.ref else (pd, "src/" + m, env)
                        p = run([os.path.abspath(b), "make", src, "--output=" + o, flag], cwd=cwd, env=env)
                        texts.append(runtime_cut.cut(open(o).read(), runtime_cut.label(b)) if p.returncode == 0 and os.path.exists(o) else "COMPILE FAILED " + (p.stdout + p.stderr).decode())
                    texts[1] = oldnames.against(a.ref, texts[1])
                    if all(t.startswith("COMPILE FAILED") for t in texts):
                        if identity_rules.meant("%s/%s" % (d, m), texts[1]): same += 1; print("note %s/%s %s: refused on purpose" % (d, m, flag))
                        else: diff += 1; print("DIFF %s/%s %s: both refuse: %s" % (d, m, flag, texts[1][-200:]))
                    elif cnames.same(*texts): same += 1
                    elif not texts[0].startswith("COMPILE FAILED") and identity_expect.listed("%s/%s" % (d, m), flag, expect):
                        nlisted += 1; print("listed %s/%s %s (%s)" % (d, m, flag, identity_expect.listed("%s/%s" % (d, m), flag, expect)))
                    else: diff += 1; print("DIFF %s/%s %s" % (d, m, flag))
        runtime_cut.report()
        refname = os.path.basename(a.ref) if os.path.basename(a.ref) not in ("fmn", "ficus") else "merge base " + os.path.basename(os.path.dirname(a.ref))[:8]
        report(diff == 0, "identity vs %s: %d C texts identical, %d differ, %d listed (the ST text of the cases; %s)" % (
            refname, same, diff, nlisted, ", ".join(IDENTITY_DIRS)))
    print("t1c2 totals: owner checks %d faults %d, TSan reports %d, %d builds" % (totals["checks"], totals["faults"], totals["tsan"], totals["builds"]))
    shutil.rmtree(tmp, ignore_errors=True)
    print("t1c2: %s" % ("%d failures" % bad if bad else "all ok"))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
