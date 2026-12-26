#!/usr/bin/env python3
"""WIN-1: build the Windows test kit on Linux, and optionally run it under Wine.

  kit.py --elm COMPILER --mingw .../bin/x86_64-w64-mingw32-clang --elm-home DIR --out DIR [--wine WINEPREFIX] [--full] [--only a,b] [--label L]

DIR/firmiana-win-kit/ and DIR/firmiana-win-kit.zip (--label WIN-C: firmiana-win-kit-WIN-C-<commit>, and the same in results.txt): exe/ (cross-built), expected/ (the output of Linux builds of the same C), check.exe
and run.bat, which runs every program on Windows and writes results.txt. In it: the acceptance suite, --rc and --no-rc (without the
two --no-rc programs that need more than 4 GiB), the runtime tests of runtime/test.sh, probe/Main.fmn (deep recursion, non-ASCII
output, Floats), a timer on the real clock, arguments and environment as UTF-8, and an exit code. WIN-B: the event loop, stdin, input
ports, C shims, host threads, the workers and a native reactor (loopcases.py; --full: more of them; --only: these alone). WIN-C:
FileSystem, a closed output pipe, refused connections and the zone (fscases.py). A case this computer or user cannot run prints SKIP and why.
The suite's Linux output is checked against runall/golden while the kit is built. With --wine the kit is also run under Wine;
the cases that Wine alone would skip (no icu.dll, no small disk) run again with a stand-in icu.dll (icu_standin.c) and a disk of 2 MB.
"""
import argparse, json, os, re, shutil, subprocess, sys, zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
TESTS = os.path.join(ROOT, "firmiana-tests")
RUNALL = os.path.join(TESTS, "runall")
TARGETS_C = os.path.join(os.path.dirname(ROOT), "targets", "c")
sys.dont_write_bytecode = True
sys.path[:0] = [HERE, RUNALL, os.path.join(TESTS, "io"), os.path.join(TESTS, "attach")]
import run_all  # noqa: E402
import run as io  # noqa: E402
import loopcases  # noqa: E402
import fscases  # noqa: E402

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
    ap.add_argument("--label")
    a = ap.parse_args()
    elm, mingw, out = os.path.abspath(a.elm), os.path.abspath(a.mingw), os.path.abspath(a.out)
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home), FIRMIANA_ELM=elm)
    env.pop("FIRMIANA_HOME", None)
    commit = subprocess.run(["git", "-C", ROOT, "rev-parse", "--short=8", "HEAD"], capture_output=True, text=True).stdout.strip() or "unknown"
    if subprocess.run(["git", "-C", ROOT, "status", "--porcelain", "--untracked-files=no"], capture_output=True, text=True).stdout: commit += "-changed"
    title = "firmiana-win-kit" + ("-%s-%s" % (a.label, commit) if a.label else "")
    kit, work = os.path.join(out, title), os.path.join(out, "work")
    for d in (kit, work):
        subprocess.run(["chmod", "-R", "u+rwX", d], capture_output=True)      # a case that was broken off leaves a folder without rights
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
            sh([os.path.join(TESTS, "fmn"), os.path.join(RUNALL, t["fmn"]), "-o", c], env=dict(env, FIRMIANA_FLAGS="--%s +RTS -M6g -RTS" % mode))
            exp = add("%s.%s" % (t["name"], mode), c)
            if run_all.normalize_c(open(exp, encoding="utf-8").read(), t["c"].get("sub", [])) != golden:
                sys.exit("%s %s: the Linux output differs from the golden file" % (t["name"], mode))

    rt = os.path.join(ROOT, "runtime")
    entries = re.search(r'^tests="(.*)"$', open(os.path.join(rt, "test.sh")).read(), re.M).group(1).split()
    for e in [] if a.only else entries:
        name, src, flags = e.split(":")
        exp = os.path.join(rt, name + ".expected")
        if not os.path.isfile(exp):     # as runtime/test.sh: variants of one source may share its expected file
            exp = os.path.join(rt, src + ".expected")
        add(name, os.path.join(rt, src + ".c"), expected=exp,
            extra=["-include", os.path.join(rt, "fmn_win.h"), "-I", TARGETS_C, "-I", rt] + [f for f in flags.split("+") if f])

    def program(name, case_dir, **kw):
        proj = os.path.join(work, "p_" + name)
        io.setup(case_dir, proj)
        # WIN-A: built by the compiler's own Windows recipe; the Linux reference is built from the same C
        sh([elm, "make", "src/Main.fmn", "--optimize", "--output=" + name, "--target=win64", "--cc=" + mingw, "+RTS", "-M6g", "-RTS"], cwd=proj, env=env)
        c = os.path.join(proj, "elm-stuff", "firmiana-native", name + ".exe.c")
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

    bat = ["@echo off", "chcp 65001 >nul", 'cd /d "%~dp0"', "if not exist out mkdir out", "if exist out\\info.txt del out\\info.txt",
           "echo Firmiana Windows kit, %s, commit %s> results.txt" % (a.label or "no label", commit), "ver >> results.txt"]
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
    bat += ["if exist out\\info.txt type out\\info.txt >> results.txt", "echo ---- end>> results.txt", "type results.txt", "echo.",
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
    readme = ["Firmiana on Windows: test kit", "",
              "1. Unzip the whole folder (do not run from inside the zip).",
              "2. Double-click run.bat. If SmartScreen asks: More info, Run anyway.",
              "3. It takes a few minutes and ends with a summary. Send back results.txt.",
              "4. Also note whether the last 'unicode:' line looked right on screen."]
    readme += ["5. Double-click console.bat, do what it says, and note whether both parts did what they should.",
               "6. Windows may ask about the firewall for win-watch or win-reactor: they only connect to this computer; either answer is fine."] if con else []
    readme += ["",
              "%d programs. Every test line of results.txt should start with PASS, or with SKIP and a reason." % len(cases),
              "Neither a network nor administrator rights are needed. The programs write only in this folder (out\\fx).",
              "",
              "Two things need something from you; without it their cases are skipped:",
              "- symbolic links (win-fs-links, iod-dirs): Windows settings, developer mode on;",
              "- a full disk (win-fs-full): a disk with less than 4 MB free, for example a small USB stick filled up. Before run.bat, in a",
              "  command window:  set FIRMIANA_SMALL_DISK=E:\\   (a folder on that disk).",
              "", "Kit %s, commit %s" % (a.label or "without a label", commit)]
    open(os.path.join(kit, "README.txt"), "wb").write(("\r\n".join(readme) + "\r\n").encode("utf-8"))

    zpath = os.path.join(out, title + ".zip")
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
        d = os.path.join(trial, title)
        subprocess.run(CAP + ["wine", "cmd", "/c", "run.bat"], cwd=d, env=wenv, input=b"\r\n", capture_output=True, timeout=3600)
        lines = open(os.path.join(d, "results.txt"), "rb").read().decode("utf-8", "replace").split("\n")
        npass = sum(l.startswith("PASS ") for l in lines)
        skipped = [l.split()[1].rstrip(":") for l in lines if l.startswith("SKIP ")]
        for l in lines:
            if l.startswith(("FAIL ", "SKIP ", "INFO ")):
                print(l.rstrip())
        for name, why in again_under_wine(skipped, dict((c[0], c[1]) for c in cases), d, work, mingw, wenv):
            print(("PASS %s (second pass)" if why is None else "FAIL %s (second pass): " + (why or "")) % name)
            npass += why is None
        left = [n for n in skipped if n in fscases.WINE_SKIPS]
        print("wine: %d of %d PASS" % (npass, len(cases) - len(left)) + (" (and %s: skipped, Wine cannot)" % ", ".join(left) if left else ""))
        return 0 if npass == len(cases) - len(left) else 1
    return 0


def again_under_wine(skipped, codes, d, work, mingw, wenv):
    """(name, None or what is wrong) of the skipped cases that a stand-in for what Wine lacks can run: icu.dll, a small disk"""
    def verdict(name, p):
        if p.returncode == 77: return "skipped again"
        r = subprocess.run(["wine", "check.exe", name, "out\\%s.out" % name, "expected\\%s.out" % name, str(p.returncode), str(codes[name])], cwd=d, env=wenv, capture_output=True, text=True, timeout=120)
        return None if r.stdout.startswith("PASS ") else r.stdout.strip() or "no verdict"

    zones = [n for n in skipped if n in fscases.ZONE_CASES]
    if zones:
        dll = os.path.join(wenv["WINEPREFIX"], "drive_c", "windows", "system32", "icu.dll")
        sh([mingw, "-std=gnu99", "-O2", "-shared", os.path.join(HERE, "icu_standin.c"), "-o", dll, "-static"])
        subprocess.run(["wineserver", "-k"], env=wenv, capture_output=True)      # Wine itself then takes TZ for its zone
        for n in zones:
            yield n, verdict(n, subprocess.run(CAP + ["wine", "runcase.exe", n], cwd=d, env=dict(wenv, TZ="Europe/Berlin"), capture_output=True, timeout=300))
        os.remove(dll)
        subprocess.run(["wineserver", "-k"], env=wenv, capture_output=True)
        info = os.path.join(d, "out", "info.txt")
        if os.path.exists(info): print(open(info, encoding="utf-8").read().strip())
    if "win-fs-full" in skipped and subprocess.run(["unshare", "-rm", "true"], capture_output=True).returncode == 0:
        small = os.path.join(work, "small")
        os.makedirs(small, exist_ok=True)
        subprocess.run(["wineserver", "-k"], env=wenv, capture_output=True)      # the server must see the disk too
        cmd = ["sh", "-c", 'cd "$0" && wine runcase.exe win-fs-full; r=$?; wineserver -k; exit $r', d]
        yield "win-fs-full", verdict("win-fs-full", subprocess.run(CAP + fscases.on_small_disk(small, cmd), env=dict(wenv, FIRMIANA_SMALL_DISK="Z:" + small.replace("/", "\\")), capture_output=True, timeout=300))


if __name__ == "__main__":
    sys.exit(main())
