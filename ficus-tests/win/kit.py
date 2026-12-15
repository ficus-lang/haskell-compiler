#!/usr/bin/env python3
"""WIN-1: build the Windows test kit on Linux, and optionally run it under Wine.

  kit.py --elm COMPILER --mingw .../bin/x86_64-w64-mingw32-clang --elm-home DIR --out DIR [--wine WINEPREFIX] [--full] [--only a,b]

DIR/ficus-win-kit/ and DIR/ficus-win-kit.zip: exe/ (cross-built), expected/ (the output of Linux builds of the same C), check.exe
and run.bat, which runs every program on Windows and writes results.txt. In it: the acceptance suite, --rc and --no-rc (without the
two --no-rc programs that need more than 4 GiB), the runtime tests of runtime/test.sh, probe/Main.fic (deep recursion, non-ASCII
output, Floats), a timer on the real clock, arguments and environment as UTF-8, and an exit code. WIN-B: the event loop, stdin, input
ports, C shims, host threads, the workers and a native reactor (loopcases.py; --full: more of them; --only: these alone).
The suite's Linux output is checked against runall/golden while the kit is built. With --wine the kit is also run under Wine.
"""
import argparse, json, os, re, shutil, subprocess, sys, zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
TESTS = os.path.join(ROOT, "ficus-tests")
RUNALL = os.path.join(TESTS, "runall")
TARGETS_C = os.path.join(os.path.dirname(ROOT), "targets", "c")
sys.dont_write_bytecode = True
sys.path[:0] = [HERE, RUNALL, os.path.join(TESTS, "io"), os.path.join(TESTS, "attach")]
import run_all  # noqa: E402
import run as io  # noqa: E402
import loopcases  # noqa: E402

FLAGS = ["-std=c99", "-ffp-contract=off", "-O2"]
TOO_BIG = {("nbody", "no-rc"), ("fannkuch", "no-rc")}
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]
ARGS = ["a b", "é€", "日本語", "*.c", "last"]
ENV = {"IOB_SET": "vé 1", "IOB_EQ": "a=b"}


def sh(cmd, **kw):
    p = subprocess.run(cmd, capture_output=True, **kw)
    if p.returncode != 0:
        sys.exit("failed: %s\n%s" % (" ".join(cmd), (p.stderr or p.stdout).decode("utf-8", "replace")[-2000:]))
    return p


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--elm", required=True)
    ap.add_argument("--mingw", required=True)
    ap.add_argument("--elm-home", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--wine", metavar="WINEPREFIX")
    ap.add_argument("--full", action="store_true")
    ap.add_argument("--only")
    a = ap.parse_args()
    elm, mingw, out = os.path.abspath(a.elm), os.path.abspath(a.mingw), os.path.abspath(a.out)
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home), FICUS_ELM=elm)
    env.pop("FICUS_HOME", None)
    kit, work = os.path.join(out, "ficus-win-kit"), os.path.join(out, "work")
    for d in (kit, work):
        shutil.rmtree(d, ignore_errors=True)
    for d in (os.path.join(kit, "exe"), os.path.join(kit, "expected"), work):
        os.makedirs(d)
    cases = []      # (name, expected exit code, arguments)

    def add(name, cfile, extra=(), args=(), code=0, run_env=None, expected=None, built=None):
        """cross-build cfile (or take `built`); the expected output is `expected`, else what a Linux build of cfile prints"""
        if built:
            shutil.copy(built, os.path.join(kit, "exe", name + ".exe"))
        else:
            sh([mingw] + FLAGS + list(extra) + [cfile, "-o", os.path.join(kit, "exe", name + ".exe"), "-lm", "-static"])
        dest = os.path.join(kit, "expected", name + ".out")
        if expected:
            shutil.copy(expected, dest)
        else:
            lin = os.path.join(work, name)
            # the Linux reference is built from the C alone: the Windows-only -include and -D flags are not passed
            sh(["gcc"] + FLAGS + [cfile, "-o", lin, "-lm"])
            p = subprocess.run(CAP + [lin] + list(args), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=dict(os.environ, **(run_env or {})), timeout=900)
            if p.returncode != code:
                sys.exit("%s on Linux: exit %d, expected %d" % (name, p.returncode, code))
            open(dest, "wb").write(p.stdout)
        cases.append((name, code, list(args)))
        print("built", name, flush=True)
        return dest

    for t in [] if a.only else json.load(open(os.path.join(RUNALL, "suite.json")))["tests"]:
        golden = open(os.path.join(RUNALL, "golden", t["name"] + ".txt"), encoding="utf-8").read().split("\n")[:-1]
        for mode in ("rc", "no-rc"):
            if (t["name"], mode) in TOO_BIG:
                continue
            c = os.path.join(work, "%s.%s.c" % (t["name"], mode))
            sh([os.path.join(TESTS, "fic"), os.path.join(RUNALL, t["fic"]), "-o", c], env=dict(env, FICUS_FLAGS="--%s +RTS -M6g -RTS" % mode))
            exp = add("%s.%s" % (t["name"], mode), c)
            if run_all.normalize_c(open(exp, encoding="utf-8").read(), t["c"].get("sub", [])) != golden:
                sys.exit("%s %s: the Linux output differs from the golden file" % (t["name"], mode))

    rt = os.path.join(ROOT, "runtime")
    entries = re.search(r'^tests="(.*)"$', open(os.path.join(rt, "test.sh")).read(), re.M).group(1).split()
    for e in [] if a.only else entries:
        name, src, flags = e.split(":")
        add(name, os.path.join(rt, src + ".c"), expected=os.path.join(rt, name + ".expected"),
            extra=["-include", os.path.join(rt, "fic_win.h"), "-I", TARGETS_C, "-I", rt] + [f for f in flags.split("+") if f])

    def program(name, case_dir, **kw):
        proj = os.path.join(work, "p_" + name)
        io.setup(case_dir, proj)
        # WIN-A: built by the compiler's own Windows recipe; the Linux reference is built from the same C
        sh([elm, "make", "src/Main.fic", "--output=" + name, "--target=win64", "--cc=" + mingw, "+RTS", "-M6g", "-RTS"], cwd=proj, env=env)
        c = os.path.join(proj, "elm-stuff", "ficus-native", name + ".exe.c")
        add(name, c, built=os.path.join(proj, name + ".exe"), **kw)

    if not a.only:
        program("probe", os.path.join(HERE, "probe"))
        program("timer", os.path.join(TESTS, "io", "cases", "iob-clock"))
        program("arguments", os.path.join(TESTS, "io", "cases", "iob-args"), args=ARGS, run_env=ENV)
        program("exitcode", os.path.join(TESTS, "io", "cases", "io-exit3"), code=3)
    loop = set()

    def loop_case(name, code):
        loop.add(name)
        cases.append((name, code, []))
        print("built", name, flush=True)

    loopcases.add_all(kit, work, elm, mingw, env, loop_case, a.full, a.only.split(",") if a.only else None)

    sh([mingw, "-std=c99", "-O2", os.path.join(HERE, "check.c"), "-o", os.path.join(kit, "check.exe"), "-static"])

    bat = ["@echo off", "chcp 65001 >nul", 'cd /d "%~dp0"', "if not exist out mkdir out", "echo Ficus Windows kit> results.txt", "ver >> results.txt"]
    sh([mingw, "-std=gnu99", "-O2", os.path.join(HERE, "launch_args.c"), "-o", os.path.join(kit, "launch_args.exe"), "-static"])
    bat += ['set "IOB_UNSET="', 'set "IOB_EMPTY="']
    for name, code, args in cases:
        command = "launch_args.exe" if args else "exe\\%s.exe" % name
        if name in loop:      # runcase.exe writes out\NAME.out
            bat += ["echo %s" % name, "runcase.exe %s" % name,
                    "check.exe %s out\\%s.out expected\\%s.out %%ERRORLEVEL%% %d >> results.txt" % (name, name, name, code)]
            continue
        bat += ["echo %s" % name,
                "%s > out\\%s.out 2>&1" % (command, name),
                "check.exe %s out\\%s.out expected\\%s.out %%ERRORLEVEL%% %d >> results.txt" % (name, name, name, code)]
    bat += ["echo ---- end>> results.txt", "type results.txt", "echo.",
            "echo Visual check: the next line should read  unicode: héllo — € 日本語", 'exe\\probe.exe | findstr /b "unicode"',
            "echo.", "echo Done. Please send back results.txt", "pause"]
    open(os.path.join(kit, "run.bat"), "wb").write(("\r\n".join(bat) + "\r\n").encode("utf-8"))
    con = loop >= {"ioc-lines", "ioc-tick"}
    if con:      # WIN-B: a person types: a console cannot be scripted from run.bat
        hand = ["@echo off", "chcp 65001 >nul", 'cd /d "%~dp0"',
                "echo 1. Type  hé€  and Enter, then  two  and Enter, then Ctrl+Z and Enter.",
                "echo    Expected:  1 3 [hé€]   then  2 3 [two]   then  end after 2 lines", "exe\\ioc-lines.exe", "echo.",
                "echo 2. Five ticks appear by themselves; only then type  hello  and Enter. Expected at the end:  main: hello", "exe\\ioc-tick.exe", "echo.", "pause"]
        open(os.path.join(kit, "console.bat"), "wb").write(("\r\n".join(hand) + "\r\n").encode("utf-8"))
    readme = ["Ficus on Windows: test kit", "",
              "1. Unzip the whole folder (do not run from inside the zip).",
              "2. Double-click run.bat. If SmartScreen asks: More info, Run anyway.",
              "3. It takes a few minutes and ends with a summary. Send back results.txt.",
              "4. Also note whether the last 'unicode:' line looked right on screen."]
    readme += ["5. Double-click console.bat, do what it says, and note whether both parts did what they should.",
               "6. Windows may ask about the firewall for win-watch or win-reactor: they only connect to this computer; either answer is fine."] if con else []
    readme += ["",
              "%d programs. Every test line of results.txt should start with PASS." % len(cases)]
    open(os.path.join(kit, "README.txt"), "wb").write(("\r\n".join(readme) + "\r\n").encode("utf-8"))

    zpath = os.path.join(out, "ficus-win-kit.zip")
    with zipfile.ZipFile(zpath, "w", zipfile.ZIP_DEFLATED) as z:
        for dp, _, fs in os.walk(kit):
            for f in sorted(fs):
                p = os.path.join(dp, f)
                z.write(p, os.path.relpath(p, out))
    print("kit: %d programs, %s (%d KiB)" % (len(cases), zpath, os.path.getsize(zpath) // 1024))

    if a.wine:
        trial = os.path.join(work, "trial")
        with zipfile.ZipFile(zpath) as z:
            z.extractall(trial)
        wenv = dict(os.environ, WINEPREFIX=os.path.abspath(a.wine), WINEDEBUG="-all", WINEDLLOVERRIDES="mscoree,mshtml=")
        d = os.path.join(trial, "ficus-win-kit")
        subprocess.run(CAP + ["wine", "cmd", "/c", "run.bat"], cwd=d, env=wenv, input=b"\r\n", capture_output=True, timeout=3600)
        lines = open(os.path.join(d, "results.txt"), "rb").read().decode("utf-8", "replace").split("\n")
        npass = sum(l.startswith("PASS ") for l in lines)
        for l in lines:
            if l.startswith("FAIL "):
                print(l.rstrip())
        print("wine: %d of %d PASS" % (npass, len(cases)))
        return 0 if npass == len(cases) else 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
