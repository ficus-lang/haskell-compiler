#!/usr/bin/env python3
"""windkit.py --exe fmn.exe --ref FIRMIANA --out DIR [--winhost DIR] [--wine PREFIX]
WIN-D2: a kit to run on a real Windows: fmn.exe, a package home with what the programs need (nothing compiled), the programs of
winsmoke.py, the files that the Linux compiler REF of the same commit makes of them, wintest.exe, and kit.exe (windkit.c), which runs
all of it without a network. WIN-D3: programs are also built, run and tested, when there is an llvm-mingw that runs on Windows: the user puts its
zip beside run.bat (README.txt; with it the kit would have 200 MB). DIR/firmiana-win-kit-WIN-D-COMMIT and its .zip. --wine: the kit is tried in a copy, not in DIR, with the
unpacked llvm-mingw of --winhost (Wine has no tar.exe, so run.bat does not unpack it there), or with winstand.c in its place."""
import argparse, hashlib, json, os, re, shutil, subprocess, sys, zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import e1build
import e1smoke
import winnative
import winsmoke

ROOT = e1build.ROOT
README = """fmn.exe on Windows: test kit

1. Unzip the whole folder to a short path, for example C:\\firmiana-kit (do not run from inside the zip).
2. Put llvm-mingw-20261202-ucrt-x86_64.zip (the C compiler; from
   https://github.com/mstorsjo/llvm-mingw/releases/tag/20261202 , the ucrt archive for Windows on x86_64) beside run.bat, or
   leave it in your Downloads folder. Do not unpack it: run.bat does that, once, into share\\firmiana\\llvm-mingw of this folder
   (700 MB). Without it the kit runs, but builds no Windows programs.
3. Double-click run.bat. If SmartScreen asks: More info, Run anyway.
4. It takes some minutes and ends with a line  ---- N passed, M failed. Send back results.txt.
   When a line says FAIL, please also send the newest folder out1, out2, .. as a zip.

Neither a network nor administrator rights are needed. The programs write only in this folder.
For one test a second window opens for a few seconds: leave it alone.
The folders with a false clang.exe, gcc.exe and so on in them are part of the test: these must not start by themselves.
Windows Defender may look at new programs first: a first run can be slower. Running it again is fine (a new folder is used).

Kit WIN-D, commit %s: fmn.exe (in bin) has `version`, `make`, `run` and `test` (and `init`, which needs a network).
"""
CASE_IMPORT = "module CaseImport exposing (main)\n\nimport Html\nimport Sub.OTher\n\n\nmain =\n    Html.text \"\"\n"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", required=True); ap.add_argument("--ref", required=True); ap.add_argument("--out", required=True); ap.add_argument("--wine"); ap.add_argument("--winhost")
    ap.add_argument("--mingw", default=os.path.join(os.path.dirname(ROOT), "tools", "llvm-mingw-20261202", "bin", "x86_64-w64-mingw32-clang"))
    a = ap.parse_args()
    ref = os.path.abspath(a.ref)
    version = subprocess.run([ref, "version"], capture_output=True, text=True, check=True).stdout
    commit = re.search(r"\(([0-9a-f]{8}), ", version).group(1)
    kit = os.path.join(os.path.abspath(a.out), "firmiana-win-kit-WIN-D-" + commit)
    if os.path.exists(kit): sys.exit("windkit: %s is there already" % kit)
    expected = os.path.join(kit, "expected"); os.makedirs(expected)
    os.makedirs(os.path.join(kit, "bin")); shutil.copy(a.exe, os.path.join(kit, "bin", "fmn.exe"))
    kernel = os.path.join(e1build.TOOL, "kernel")
    subprocess.run([a.mingw, "-O1", "-w", os.path.join(HERE, "windkit.c"), "-static", "-o", os.path.join(kit, "kit.exe")], check=True)
    stand = [a.mingw, "-O1", "-w", "-municode", os.path.join(HERE, "winstand.c"), "-static", "-lws2_32", "-o"]
    subprocess.run(stand[:-1] + ["-o", os.path.join(kit, "ctrlc.exe")], check=True)
    subprocess.run([a.mingw, "-O1", "-w", "-I" + os.path.join(ROOT, "runtime"), "-I" + kernel, os.path.join(HERE, "wintest.c"), os.path.join(kernel, "t5_win_fs.c"),
                    os.path.join(kernel, "t5_win_proc.c"), "-o", os.path.join(kit, "wintest.exe"), "-static", "-lshell32", "-lole32", "-luuid"], check=True)

    # the projects, and the packages that they name
    projects = os.path.join(kit, "projects"); mains = {}
    tests = {t["name"]: os.path.normpath(os.path.join(ROOT, "firmiana-tests", "runall", t["fmn"])) for t in json.load(open(os.path.join(ROOT, "firmiana-tests", "runall", "suite.json")))["tests"]}
    def elm_json(d, direct, indirect):
        json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": direct, "indirect": indirect},
                   "test-dependencies": {"direct": {}, "indirect": {}}}, open(os.path.join(d, "elm.json"), "w"))
    d = os.path.join(projects, "hello"); os.makedirs(os.path.join(d, "src")); open(os.path.join(d, "src", "Hello.elm"), "w").write(winsmoke.HELLO)
    elm_json(d, {"elm/core": "1.0.5"}, {"elm/json": "1.1.3"}); mains["hello"] = "src/Hello.elm"
    for name in winsmoke.PROGRAMS:
        root = os.path.dirname(tests[name])
        while not os.path.exists(os.path.join(root, "elm.json")): root = os.path.dirname(root)
        mains[name] = os.path.relpath(tests[name], root)
        d = os.path.join(projects, name); os.makedirs(d); shutil.copy(os.path.join(root, "elm.json"), d)
        for s in json.load(open(os.path.join(root, "elm.json")))["source-directories"]: shutil.copytree(os.path.join(root, s), os.path.join(d, s))
    d = os.path.join(projects, "errors"); os.makedirs(os.path.join(d, "src", "Sub"))
    for f, s in list(winsmoke.ERROR_FILES.items()) + [(m + ".elm", s) for m, (_, s) in winsmoke.ERRORS.items()] + [("CaseImport.elm", CASE_IMPORT)]: open(os.path.join(d, "src", f), "w").write(s)
    elm_json(d, {"elm/core": "1.0.5", "elm/html": "1.0.1"}, {"elm/json": "1.1.3", "elm/virtual-dom": "1.0.6"})
    d = os.path.join(projects, "native"); os.makedirs(os.path.join(d, "src")); open(os.path.join(d, "src", "Echo.fmn"), "w").write(winnative.ECHO)
    elm_json(d, {"elm/core": "1.0.5"}, {"elm/json": "1.1.3"})
    d = os.path.join(projects, "shim"); winnative.shim_project(d)
    shutil.copytree(os.path.join(ROOT, "firmiana-tests", "test1", "project"), os.path.join(projects, "tests"))
    need = set()
    for p in os.listdir(projects):
        j = json.load(open(os.path.join(projects, p, "elm.json")))
        for k in ("dependencies", "test-dependencies"): need |= {x for part in j[k].values() for x in part.items()}
    packages = os.path.join(kit, "home", "0.19.3", "packages"); source = os.path.join(e1smoke.HOME_SRC, "packages")
    for name, v in sorted(need): shutil.copytree(os.path.join(source, name, v), os.path.join(packages, name, v), ignore=shutil.ignore_patterns("artifacts*"))
    shutil.copy(os.path.join(source, "registry.dat"), packages)

    # what Linux makes of them, with the same packages and no network
    work = os.path.join(os.path.abspath(a.out), "linux-" + commit); shutil.rmtree(work, ignore_errors=True); shutil.copytree(projects, os.path.join(work, "p")); shutil.copytree(os.path.join(kit, "home"), os.path.join(work, "home"))
    env = dict(e1smoke.env_for(os.path.join(work, "home")), http_proxy="http://127.0.0.1:9", https_proxy="http://127.0.0.1:9")
    def linux(name, args, code):
        p = subprocess.run(winsmoke.CAP + [ref] + args, cwd=os.path.join(work, "p", name), env=env, capture_output=True, text=True)
        if p.returncode != code: sys.exit("windkit: %s %s: exit %d\n%s" % (name, args, p.returncode, p.stdout + p.stderr))
        return p
    odd, long_home = "naïve λ folder", "odd home é\\" + "\\".join(["long " + "x" * 90] * 3)
    cases = ["copy|home|home", "copy|home|" + long_home, "copy|projects|plain", "copy|projects|" + odd, "copy|bin|alone\\bin"]
    for args in ("version", "--version"):
        open(os.path.join(expected, args.strip("-") + ("2" if "-" in args else "") + ".txt"), "w").write(linux("hello", [args], 0).stdout)
        cases.append("text|fmn %s|plain\\hello|home|0|%s.txt||%s" % (args, args.strip("-") + ("2" if "-" in args else ""), args))
    cases.append("layer|the layer alone (wintest.exe): files, locks, processes, the false clang.exe")
    for name in ["hello"] + winsmoke.PROGRAMS:
        for x in ("js", "c"):
            linux(name, ["make", mains[name], "--output=main." + x], 0); shutil.copy(os.path.join(work, "p", name, "main." + x), os.path.join(expected, "%s.%s" % (name, x)))
            cases.append("file|%s to %s|plain\\%s|home|0|%s.%s|main.%s|make %s --output=main.%s" % (name, x, name, name, x, x, mains[name], x))
            cases.append("file|%s to %s, a folder with a space and letters that are not ASCII, long package paths|%s\\%s|%s|0|%s.%s|main.%s|make %s --output=main.%s" % (name, x, odd, name, long_home, name, x, x, mains[name], x))
    for name, title, args in [(m, t, "src/%s.elm --output=/dev/null" % m) for m, (t, _) in winsmoke.ERRORS.items()] + [("None", "FILE NOT FOUND", "src/None.elm --output=x.js"), ("Json", "TYPE MISMATCH", "src/Type.elm --report=json --output=/dev/null")]:
        said = linux("errors", ["make"] + args.split(), 1).stderr
        if title not in said: sys.exit("windkit: %s: no %s" % (name, title))
        open(os.path.join(expected, "error-%s.txt" % name), "w").write(said.replace(os.path.join(work, "p", "errors"), "DIR"))
        for where, home in (("plain", "home"), (odd, long_home)): cases.append("report|report %s%s|%s\\errors|%s|1|error-%s.txt||make %s" % (name, "" if where == "plain" else ", the odd folder", where, home, name, args))
    # upper and lower case: Windows finds a file by any of them
    cases += ["titles|a module imported as Sub.OTher, the file is Sub\\Other.elm|plain\\errors|home|1|MODULE NOT FOUND,MODULE NAME MISMATCH||make src/CaseImport.elm --output=/dev/null",
              "titles|src/HELLO.elm, the file is Hello.elm|plain\\hello|home|1|FILE NOT FOUND,MODULE NAME MISMATCH||make src/HELLO.elm --output=case.js",
              "file|the folder asked for as PLAIN\\HELLO|PLAIN\\HELLO|home|0|hello.js|main2.js|make src/Hello.elm --output=main2.js"]
    # a compiler is looked up in PATH only. Here ".", "" and one folder are in PATH; hello.exe is never made
    for f in ("clang", "gcc", "x86_64-w64-mingw32-clang"): cases.append("false|plain\\hello\\%s.exe" % f)
    cases.append("false|tools λ\\x86_64-w64-mingw32-clang.exe")
    exe = "make src/Hello.elm --output=hello.exe --target=win64"
    cases += ["lookup|a false clang.exe in the project, none in PATH|plain\\hello|home|1|none|nothing here|" + exe,
              "lookup|a false clang.exe in the project, another in PATH|plain\\hello|home|1|tools λ\\x86_64-w64-mingw32-clang.exe|tools λ|" + exe]
    # programs: Linux's own say what is expected
    def put(name, data): open(os.path.join(expected, name), "wb").write(data if isinstance(data, bytes) else data.encode())
    words, quoted, lines = ["one", "two words", "naïve λ"], '-- one "two words" "naïve λ"', "a b\r\nλ é\r\nlast"
    put("stdin.txt", lines)
    p = subprocess.run(winsmoke.CAP + [ref, "run", "src/Echo.fmn", "--"] + words, cwd=os.path.join(work, "p", "native"), env=env, input=lines.replace("\r", "").encode(), capture_output=True)
    if p.returncode != 43: sys.exit("windkit: Echo: exit %d\n%s" % (p.returncode, p.stderr.decode()))
    put("echo.txt", p.stdout); put("empty.txt", ""); put("shim.txt", "hi λ 42\n"); put("ctrlc.txt", "C000013A\n")
    p = subprocess.run(winsmoke.CAP + [ref, "test", "tests/SmokeTests.elm", "--seed", "42", "--fuzz", "25"], cwd=os.path.join(work, "p", "tests"), env=env, capture_output=True, text=True)
    if "Running " not in p.stdout: sys.exit("windkit: fmn test: %s" % (p.stdout + p.stderr))
    put("tests.txt", "\n".join(l for l in p.stdout.split("\n") if not l.startswith("Duration:"))); tests_code = p.returncode
    deep = "\\".join(["deep " + "y" * 60] * 4); long_project = "*240"     # kit.exe: a folder whose whole path has 240 characters; a current directory must be below 260
    cases += ["native", "copy|projects|native plain", "copy|projects|" + odd + " 2", "copy|projects\\native|" + long_project]
    for where in ("native plain", odd + " 2"):
        cases.append("text|fmn run, %s|%s\\native|home|43|echo.txt|stdin.txt|run src/Echo.fmn %s" % (where, where, quoted))
    n = "native plain\\native"
    for out, more in (("app", ""), ("b.exe", " --target=native"), ("c", " --target=win64")):
        exe_ = out if out.endswith(".exe") else out + ".exe"
        cases += ["text|make --output=%s%s|%s|home|0|empty.txt||make src/Echo.fmn --output=%s%s --report=json" % (out, more, n, out, more), "prog|%s says what Linux's says|%s|home|43|echo.txt|%s|%s" % (exe_, n, exe_, quoted[3:])]
    cases += ["text|a c-ffi shim|%s\\shim|home|0|shim.txt||run src/Shim.fmn" % (odd + " 2"),
              "text|the exit code of a crash goes through fmn run|%s\\shim|home|-1073741819|shim.txt||run src/Shim.fmn -- crash" % (odd + " 2"),
              "ctrlc|Ctrl+C during fmn run|%s\\shim|home|-1073741510|ctrlc.txt||60 ..\\..\\..\\bin\\fmn.exe run src/Shim.fmn -- wait here" % (odd + " 2"),
              "text|fmn test|%s\\tests|home|%d|tests.txt||test tests/SmokeTests.elm --seed 42 --fuzz 25" % (odd + " 2", tests_code)]
    for f in ("clang", "gcc", "x86_64-w64-mingw32-clang"): cases.append("false|%s\\%s.exe" % (n, f))
    cases += ["beside|false compilers in the project, llvm-mingw beside fmn.exe|%s|home|0|none|nothing here|make src/Echo.fmn --output=d" % n,
              "maybe|fmn run in a project folder of 240 characters (the C file has over 260)|%s|home|43|echo.txt|stdin.txt|run src/Echo.fmn %s" % (long_project, quoted),
              "maybe|--output in a path of over 260 characters|%s|home|0|empty.txt||make src/Echo.fmn --report=json --output=%s" % (n, '"' + deep + "\\" + "z" * 60 + '"')]
    open(os.path.join(kit, "cases.txt"), "w").write("\r\n".join(cases) + "\r\n")
    open(os.path.join(kit, "README.txt"), "w", newline="").write((README % commit).replace("\n", "\r\n"))
    open(os.path.join(kit, "run.bat"), "w", newline="").write("\r\n".join(["@echo off", "chcp 65001 >nul", 'cd /d "%~dp0"', "echo fmn.exe on Windows, kit WIN-D, commit " + commit + "> results.txt", "ver >> results.txt",
        "set T=share\\firmiana\\llvm-mingw", "if exist %T%\\bin\\x86_64-w64-mingw32-clang.exe goto run",
        "set Z=", "for %%f in (\"%USERPROFILE%\\Downloads\\llvm-mingw-*-ucrt-x86_64.zip\" \"llvm-mingw-*-ucrt-x86_64.zip\") do set Z=%%~ff", "if not defined Z goto run",
        "echo Unpacking %Z% ...", "echo INFO llvm-mingw from %Z%>> results.txt", "rmdir /s /q unpack 2>nul", "mkdir unpack", "%SystemRoot%\\System32\\tar.exe -xf \"%Z%\" -C unpack", "if not exist share\\firmiana mkdir share\\firmiana",
        "for /d %%d in (unpack\\llvm-mingw-*) do move \"%%d\" %T% >nul", "rmdir /s /q unpack 2>nul", ":run",
        "kit.exe", "echo.", "echo Done. Please send back results.txt", "pause", ""]))
    shutil.rmtree(work)
    z = kit + ".zip"
    with zipfile.ZipFile(z, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as f:
        for where, dirs, names in os.walk(kit):
            dirs.sort()
            for n in sorted(names): p = os.path.join(where, n); f.write(p, os.path.relpath(p, os.path.dirname(kit)))
    print("%s\nsha256 %s, %d bytes, %d lines of cases" % (z, hashlib.sha256(open(z, "rb").read()).hexdigest(), os.path.getsize(z), len(cases)))
    if a.wine:
        t = os.path.join(os.path.abspath(a.wine), "try"); shutil.rmtree(t, ignore_errors=True); os.makedirs(t)
        zipfile.ZipFile(z).extractall(t)
        wenv = dict(os.environ, WINEPREFIX=os.path.join(os.path.abspath(a.wine), "wine"), WINEDEBUG="-all", WINEDLLOVERRIDES="mscoree,mshtml=")
        share = os.path.join(t, os.path.basename(kit), "share", "firmiana"); os.makedirs(share)
        if a.winhost: os.symlink(os.path.abspath(a.winhost), os.path.join(share, "llvm-mingw"))
        else:
            wenv["FIRMIANA_STANDIN"] = winnative.Standin(a.mingw, wenv["WINEPREFIX"]).env
            b = os.path.join(share, "llvm-mingw", "bin"); os.makedirs(b)
            for f in (winnative.CLANG, "llvm-windres"): subprocess.run(stand + [os.path.join(b, f + ".exe")], check=True)
        subprocess.run(winsmoke.CAP + ["wine", "cmd", "/c", "run.bat"], cwd=os.path.join(t, os.path.basename(kit)), env=wenv, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        print(open(os.path.join(t, os.path.basename(kit), "results.txt"), errors="replace").read())


if __name__ == "__main__":
    main()
