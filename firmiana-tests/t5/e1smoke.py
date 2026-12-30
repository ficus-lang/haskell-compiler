#!/usr/bin/env python3
"""e1smoke.py --new EXE --ref EXE [--gen EXE] [--work DIR] [--runs 3] [--only suite,test1,run,manifest,commands,repl,reactor,init,time]
T5-E1: the translated compiler (NEW, from e1build.py) against the Haskell one (REF) on what `make` and `init` do.

suite  each program of firmiana-tests/runall/suite.json: `make MAIN --output=main.c` in a copy of its project, the C byte for byte
test1  the runner that GEN's (else REF's) `fmn test` writes for firmiana-tests/test1/project: `make src/<main> --output=runner.c`, both
       (T5-FP: a translated REF has no `test`, so the Haskell compiler is GEN then)
run    WIN-D3: `fmn run` (arguments, stdin, stdout, stderr, exit code, a program ended by a signal) and `fmn test` of test1/project, NEW
       against GEN or else REF (what stays visible of the progress lines)
manifest  elm.json with a "firmiana" object: the C settings, a field that is not known, a wrong value: exit code, text and C. Against GEN when it is
       given: REF may be translated too, with the same mistake (T5-eq: every field was "unknown", byte strings compared by their place)
commands  WIN-D4a: `install`, `diff`, `bump` and `gui` (pkgcmds.py), NEW against GEN or else REF
gitpkg    REG-R1: `install` and `make` with packages from git and firmiana.lock (gitpkgcmds.py), NEW against GEN or else REF
repl      WIN-D4b1: `repl` on a pipe and Ctrl+C, Ctrl+D on a pseudo-terminal (replcmds.py), NEW against GEN or else REF
reactor   WIN-D4b3: `reactor` (reactorcmds.py): the same requests, status, body and headers, NEW against GEN or else REF; that one against
       Elm's reactor (bin/elm0193 of the workspace, when it is there): different only as decided
init   `echo y | init` in an empty directory, every file it writes (and the exit code, the text)
time   cold (fresh package home and project, every package built) and warm (a second `make`), RUNS times each, both:
       dx0's commands (init, the counter to HTML, Hello to .c) and test1's runner to .c; CPU s, peak MB, elapsed s
Each project has its own copy of elm-home-difftest, per compiler (no shared caches). Every command runs under systemd-run
(MemoryMax=10G, no swap), timeout and /usr/bin/time."""
import argparse, filecmp, glob, json, os, re, shutil, statistics, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
W = os.path.dirname(ROOT) if os.path.isdir(os.path.join(os.path.dirname(ROOT), "targets")) else ROOT
HOME_SRC = os.path.join(W, "elm-home-difftest", "0.19.3")

HELLO = """port module Hello exposing (main)


port output : String -> Cmd msg


main : Program (List String) () ()
main =
    Platform.worker
        { init = \\args -> ( (), output ("Hello from Firmiana! " ++ String.join "|" args) )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""


def env_for(home):
    e = dict(os.environ, ELM_HOME=home, CC="gcc")
    for k in ("FIRMIANA_HOME", "FMN_FLAGS", "FMN_FLAGS_FILE", "FIRMIANA_SELFHOST"): e.pop(k, None)
    e["PATH"] = ":".join(p for p in e.get("PATH", "").split(":") if "wasi-sdk" not in p)
    return e


def run(cmd, cwd, env, log, stdin=None, limit=1800):
    """(exit code, CPU s, peak MB, elapsed s, output)"""
    with open(log, "w") as f:
        p = subprocess.run(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--",
                            "/usr/bin/time", "-f", "%U %S %M %e", "-o", log + ".time", "timeout", str(limit)] + cmd,
                           cwd=cwd, env=env, stdout=f, stderr=subprocess.STDOUT, input=stdin)
    t = open(log + ".time").read().strip().split("\n")[-1].split()
    out = open(log, errors="replace").read()
    if len(t) < 4: return p.returncode, 0.0, 0, 0.0, out
    return p.returncode, float(t[0]) + float(t[1]), int(t[2]) // 1024, float(t[3]), out


def fresh_home(d):
    shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    subprocess.run(["cp", "-r", "--reflink=auto", HOME_SRC, d + "/"], check=True)
    return d


def copy_project(src, dst):
    shutil.rmtree(dst, ignore_errors=True)
    shutil.copytree(src, dst, ignore=shutil.ignore_patterns("elm-stuff", "runner.js", "*.c", "*.o"))
    return dst


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--new", required=True); ap.add_argument("--ref", required=True)
    ap.add_argument("--gen")
    ap.add_argument("--work", default=os.path.join(os.environ.get("TMPDIR", "/tmp"), "t5-e1-smoke"))
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--only", default="suite,test1,run,manifest,commands,gitpkg,repl,reactor,init,time")
    a = ap.parse_args()
    comps = {"new": os.path.abspath(a.new), "ref": os.path.abspath(a.ref)}
    work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True)
    only = a.only.split(",")
    homes = {k: fresh_home(os.path.join(work, "home-" + k)) for k in comps}
    bad = 0
    results = {}

    def say(ok, text):
        nonlocal bad
        bad += not ok
        print(("ok   " if ok else "FAIL ") + text, flush=True)

    if "suite" in only:
        # the programs of firmiana-tests/runall/suite.json, as a3b_identity.py takes them (13 distinct .fmn sources)
        runall = os.path.join(ROOT, "firmiana-tests", "runall")
        seen = []
        for t in json.load(open(os.path.join(runall, "suite.json")))["tests"]:
            src = os.path.normpath(os.path.join(runall, t["fmn"]))
            if src not in seen: seen.append(src)
        for src in seen:
            proj = os.path.dirname(src)
            while not os.path.exists(os.path.join(proj, "elm.json")): proj = os.path.dirname(proj)
            name = os.path.basename(src)[:-4]
            outs = {}
            for k, exe in comps.items():
                d = copy_project(proj, os.path.join(work, "suite", k, name))
                rc, cpu, mb, wall, out = run([exe, "make", os.path.relpath(src, proj), "--output=main.c"], d, env_for(homes[k]), os.path.join(d, "make.log"))
                outs[k] = (rc, os.path.join(d, "main.c"), out, cpu)
            same = outs["new"][0] == outs["ref"][0] == 0 and filecmp.cmp(outs["new"][1], outs["ref"][1], shallow=False)
            say(same, "suite %s: C equal (%s)" % (name, ", ".join("%s exit %d %.1f s" % (k, v[0], v[3]) for k, v in outs.items())))
            if not same: print(outs["new"][2][-2000:], outs["ref"][2][-1000:])

    if "test1" in only or "time" in only:
        # the runner that REF's `fmn test` writes (elm-stuff/firmiana-test), once
        gen = os.path.join(work, "test1-gen")
        if not os.path.isdir(os.path.join(gen, "src")):
            proj = copy_project(os.path.join(ROOT, "firmiana-tests", "test1", "project"), os.path.join(work, "test1-project"))
            rc, _, _, _, out = run([os.path.abspath(a.gen) if a.gen else comps["ref"], "test", "--seed", "42", "--fuzz", "25"], proj, env_for(fresh_home(os.path.join(work, "home-gen"))), os.path.join(work, "test1-gen.log"))
            shutil.rmtree(gen, ignore_errors=True)
            shutil.copytree(os.path.join(proj, "elm-stuff", "firmiana-test"), gen, ignore=shutil.ignore_patterns("elm-stuff", "runner"))
            # its own src by absolute path: in each copy, its own (the project's src and tests stay absolute)
            j = json.load(open(os.path.join(gen, "elm.json")))
            j["source-directories"] = ["src" if d.endswith(os.path.join("elm-stuff", "firmiana-test", "src")) else d for d in j["source-directories"]]
            json.dump(j, open(os.path.join(gen, "elm.json"), "w"), indent=4)
        runner_main = os.path.relpath(glob.glob(os.path.join(gen, "src", "*.fmn"))[0], gen)

    if "test1" in only:
        outs = {}
        for k, exe in comps.items():
            d = copy_project(gen, os.path.join(work, "test1", k))
            rc, cpu, mb, wall, out = run([exe, "make", runner_main, "--output=runner.c"], d, env_for(homes[k]), os.path.join(d, "make.log"))
            outs[k] = (rc, os.path.join(d, "runner.c"), out, cpu)
        same = outs["new"][0] == outs["ref"][0] == 0 and filecmp.cmp(outs["new"][1], outs["ref"][1], shallow=False)
        say(same, "test1 runner (%s): C equal (%s)" % (runner_main, ", ".join("%s exit %d %.1f s" % (k, v[0], v[3]) for k, v in outs.items())))
        if not same and outs["new"][0]: print(outs["new"][2][-3000:])

    if "run" in only:
        import winnative
        pair = {"new": comps["new"], "ref": os.path.abspath(a.gen) if a.gen else comps["ref"]}
        rhomes = {k: fresh_home(os.path.join(work, "home-run-" + k)) for k in pair}
        dirs = {k: os.path.join(work, "run", k) for k in pair}
        for d in dirs.values():
            shutil.rmtree(d, ignore_errors=True); shutil.copytree(os.path.join(ROOT, "firmiana-tests", "test1", "project"), d); os.makedirs(os.path.join(d, "src"), exist_ok=True)
            open(os.path.join(d, "src", "Echo.fmn"), "w").write(winnative.ECHO); open(os.path.join(d, "src", "Broken.fmn"), "w").write(winnative.BROKEN)
            winnative.shim_project(os.path.join(d, "shim"))
            # FFI-CHECK: the same with a C function of another signature: the header, the units and the report of ShimCheck
            winnative.shim_project(os.path.join(d, "shim wrong"))
            c = os.path.join(d, "shim wrong", "c", "shim.c"); text = open(c).read()
            assert "shim_scale(int64_t x)" in text; open(c, "w").write(text.replace("shim_scale(int64_t x)", "shim_scale(double x)"))
        for name, args, stdin, code in (("run with a c-ffi shim", ["run", "src/Shim.fmn"], b"", 0), ("run with a shim wrong in its signature", ["run", "src/Shim.fmn"], b"", 1), ("run", ["run", "src/Echo.fmn", "--", "one", "two words", "na\u00efve \u03bb", ""], b"a b\nlast", 42),
                                        ("run of a program that does not compile", ["run", "src/Broken.fmn"], b"", 1),
                                        ("test", ["test", "--seed", "42", "--fuzz", "25"], b"", 2), ("test of no file", ["test", "nothing"], b"", 1)):
            got = {}
            for k, exe in pair.items():
                p = subprocess.run(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "900", exe] + args, cwd=os.path.join(dirs[k], "shim wrong" if "wrong" in name else "shim") if "shim" in name else dirs[k], env=env_for(rhomes[k]), input=stdin, capture_output=True)
                got[k] = (p.returncode,) + tuple("\n".join(l.split("\r")[-1] for l in t.decode(errors="replace").replace(dirs[k], "DIR").split("\n") if not l.startswith("Duration:")) for t in (p.stdout, p.stderr))
            # the folder of `fmn run` has the process number in its name, and the C compiler prints it
            got = {k: v[:1] + tuple(re.sub(r"firmiana-run\d+", "firmiana-runN", s) for s in v[1:]) for k, v in got.items()}
            if "wrong" in name: say(b"C SIGNATURE MISMATCH" in p.stderr, name + ": the title of the report")
            say(got["new"] == got["ref"] and got["ref"][0] == code, "%s: exit code %d, stdout and stderr equal" % (name, code))
            if got["new"] != got["ref"]: print("new", got["new"], "\nref", got["ref"])

    if "manifest" in only:
        pair = {"new": comps["new"], "haskell": os.path.abspath(a.gen) if a.gen else comps["ref"]}
        mhomes = {k: fresh_home(os.path.join(work, "home-manifest-" + k)) for k in pair}
        outline = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}}, "test-dependencies": {"direct": {}, "indirect": {}}}
        for name, code, settings in (("every field of c-ffi", 0, {"sources": ["c/shim.c"], "include-dirs": ["c"], "pkg-config": [], "libraries": ["m"], "cflags": ["-DA=1"], "ldflags": []}),
                                     ("an unknown field of c-ffi", 1, {"sources": ["c/shim.c"], "source": ["c/shim.c"]}), ("a wrong value in c-ffi", 1, {"sources": "c/shim.c"})):
            got = {}
            for k, exe in pair.items():
                d = os.path.join(work, "manifest", k); shutil.rmtree(d, ignore_errors=True); os.makedirs(os.path.join(d, "src")); os.makedirs(os.path.join(d, "c"))
                json.dump(dict(outline, firmiana={"c-ffi": settings}), open(os.path.join(d, "elm.json"), "w"), indent=4)
                open(os.path.join(d, "src", "Hello.fmn"), "w").write(HELLO); open(os.path.join(d, "c", "shim.c"), "w").write("int shim;\n")
                rc, _, _, _, out = run([exe, "make", "src/Hello.fmn", "--output=hello.c"], d, env_for(mhomes[k]), os.path.join(work, "manifest-%s.log" % k))
                c = os.path.join(d, "hello.c")
                # without the progress, whose lines depend on the threads
                lines = [l for l in out.replace(d, "DIR").replace("\r", "\n").split("\n") if l.strip() and not re.match(r"(Verifying dependencies|Compiling) [(.]", l)]
                # INTEG-23: stdout (progress) and stderr (the report) share one file, so where a progress line lands varies: the
                # progress lines are compared as a set with counts, the other lines in order (the same lines as before)
                prog = lambda l: re.match(r"\s*(Dependencies ready!|Starting downloads\.\.\.|\u25cf )", l)
                text = "\n".join([l for l in lines if not prog(l)] + ["-- progress, sorted:"] + sorted(l for l in lines if prog(l)))
                got[k] = (rc, text, open(c, "rb").read() if os.path.exists(c) else b"")
            say(got["new"] == got["haskell"] and got["haskell"][0] == code, "manifest, %s: exit code %d, text and C equal" % (name, code))
            if got["new"] != got["haskell"]: print("\n".join("%s exit %d, %d bytes of C\n%s" % (k, v[0], len(v[2]), v[1][-1500:]) for k, v in got.items()))

    if "commands" in only:
        rc, _, _, _, out = run([sys.executable, os.path.join(HERE, "pkgcmds.py"), "--new", comps["new"], "--ref", os.path.abspath(a.gen) if a.gen else comps["ref"], "--work", os.path.join(work, "commands")],
                               work, dict(os.environ), os.path.join(work, "commands.log"))
        say(rc == 0, "install, diff, bump, gui: %s" % out.strip().split("\n")[-1])
        if rc: print(out[out.find("FAIL"):][:6000])

    if "gitpkg" in only:
        rc, _, _, _, out = run([sys.executable, os.path.join(HERE, "gitpkgcmds.py"), "--new", comps["new"], "--compiler", os.path.abspath(a.gen) if a.gen else comps["ref"], "--work", os.path.join(work, "gitpkg")],
                               work, dict(os.environ), os.path.join(work, "gitpkg.log"))
        say(rc == 0, "git packages: %s" % out.strip().split("\n")[-1])
        if rc: print(out[out.find("FAIL"):][:6000])
        # PKG-FMN: packages with .fmn modules
        rc, _, _, _, out = run([sys.executable, os.path.join(HERE, "fmnpkgcmds.py"), "--new", comps["new"], "--compiler", os.path.abspath(a.gen) if a.gen else comps["ref"], "--work", os.path.join(work, "fmnpkg")],
                               work, dict(os.environ), os.path.join(work, "fmnpkg.log"))
        say(rc == 0, "packages with .fmn modules: %s" % out.strip().split("\n")[-1])
        if rc: print(out[out.find("FAIL"):][:6000])

    if "repl" in only:
        rc, _, _, _, out = run([sys.executable, os.path.join(HERE, "replcmds.py"), "--new", comps["new"], "--ref", os.path.abspath(a.gen) if a.gen else comps["ref"], "--work", os.path.join(work, "repl")],
                               work, dict(os.environ), os.path.join(work, "repl.log"), limit=3600)
        say(rc == 0, "repl: %s" % out.strip().split("\n")[-1])
        if rc: print(out[out.find("FAIL"):][:6000])

    if "reactor" in only:
        elm = os.path.join(W, "bin", "elm0193")
        rc, _, _, _, out = run([sys.executable, os.path.join(HERE, "reactorcmds.py"), "--new", comps["new"], "--ref", os.path.abspath(a.gen) if a.gen else comps["ref"], "--work", os.path.join(work, "reactor")]
                               + (["--elm", elm] if os.path.exists(elm) else []), work, dict(os.environ), os.path.join(work, "reactor.log"), limit=3600)
        say(rc == 0, "reactor: %s" % out.strip().split("\n")[-1])
        if rc: print(out[out.find("FAIL"):][:6000])

    if "init" in only:
        got = {}
        for k, exe in comps.items():
            d = os.path.join(work, "init", k); shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
            rc, _, _, _, out = run([exe, "init"], d, env_for(homes[k]), os.path.join(work, "init-%s.log" % k), stdin=b"y\n")
            files = {os.path.relpath(os.path.join(p, f), d): open(os.path.join(p, f), "rb").read() for p, _, fs in os.walk(d) for f in fs}
            got[k] = (rc, out, files)
        say(got["new"] == got["ref"], "init: exit code, text and files equal (%s)" % ", ".join(sorted(got["ref"][2])))
        if got["new"] != got["ref"]:
            for k in comps: print("  %s exit %d files %s\n%s" % (k, got[k][0], sorted(got[k][2]), got[k][1][-1500:]))
        # and the help texts
        for args in (["--help"], ["make", "--help"], ["run", "--help"], ["test", "--help"], ["install", "--help"], ["diff", "--help"], ["bump", "--help"], ["gui"], [], ["frobnicate"], ["make", "--frob"]):
            texts = {k: run([exe] + args, work, env_for(homes[k]), os.path.join(work, "help-%s.log" % k))[::4] for k, exe in comps.items()}
            texts = {k: (v[0], v[1]) for k, v in texts.items()}
            print("     %-16s new %s ref: exit %d %d" % (" ".join(args) or "(no args)", "==" if texts["new"] == texts["ref"] else "!=", texts["new"][0], texts["ref"][0]))

    if "time" in only:
        def dx0(k, exe, i):
            """init, the counter to HTML, Hello to .c: cold (fresh home), then the same makes warm"""
            d = os.path.join(work, "time", "dx0-%s-%d" % (k, i)); shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
            env = env_for(fresh_home(os.path.join(work, "time", "home-%s-%d" % (k, i))))
            total = [0.0, 0, 0.0]; ok = True
            steps = [(["init"], b"y\n"), (["make", "src/Main.fmn", "--output=main.html"], None), (["make", "src/Hello.fmn", "--output=hello.c"], None)]
            for n, (args, stdin) in enumerate(steps):
                if n == 2: open(os.path.join(d, "src", "Hello.fmn"), "w").write(HELLO)
                rc, cpu, mb, wall, out = run([exe] + args, d, env, os.path.join(d, "step%d.log" % n), stdin=stdin)
                ok = ok and rc == 0; total = [total[0] + cpu, max(total[1], mb), total[2] + wall]
            warm = [0.0, 0, 0.0]
            for n, (args, _) in enumerate(steps[1:]):
                rc, cpu, mb, wall, out = run([exe] + args, d, env, os.path.join(d, "warm%d.log" % n))
                ok = ok and rc == 0; warm = [warm[0] + cpu, max(warm[1], mb), warm[2] + wall]
            return ok, total, warm

        def test1(k, exe, i):
            d = copy_project(gen, os.path.join(work, "time", "test1-%s-%d" % (k, i)))
            env = env_for(fresh_home(os.path.join(work, "time", "home-%s-%d" % (k, i))))
            rc, cpu, mb, wall, _ = run([exe, "make", runner_main, "--output=runner.c"], d, env, os.path.join(d, "cold.log"))
            rc2, cpu2, mb2, wall2, _ = run([exe, "make", runner_main, "--output=runner.c"], d, env, os.path.join(d, "warm.log"))
            return rc == 0 and rc2 == 0, [cpu, mb, wall], [cpu2, mb2, wall2]

        for name, f in (("dx0", dx0), ("test1", test1)):
            for k, exe in comps.items():
                rows = [f(k, exe, i) for i in range(a.runs)]
                results.setdefault(name, {})[k] = rows
                for part, j in (("cold", 1), ("warm", 2)):
                    cpu = [r[j][0] for r in rows]; mb = [r[j][1] for r in rows]; wall = [r[j][2] for r in rows]
                    print("time %-5s %-4s %s: CPU %s s (median %.2f), peak %d MB, elapsed median %.2f s%s" % (
                        name, part, k, " ".join("%.2f" % c for c in cpu), statistics.median(cpu), max(mb), statistics.median(wall),
                        "" if all(r[0] for r in rows) else "  (A STEP FAILED)"), flush=True)
            json.dump(results, open(os.path.join(work, "e1smoke-time.json"), "w"), indent=1)
    print("e1smoke: %d failed" % bad)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
