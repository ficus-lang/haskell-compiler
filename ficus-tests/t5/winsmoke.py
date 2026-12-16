#!/usr/bin/env python3
"""winsmoke.py --exe ficus.exe --ref FICUS [--mingw CLANG] [--work DIR] [--only layer,version,make,errors]
WIN-D: the self-hosted compiler on Windows (winbuild.py), run under Wine, against a Linux compiler of the same commit.

layer    wintest.c: the files, locks and processes of t5_win_*.c alone
version  `ficus version` and `--version`
make     hello and five programs of ficus-tests/runall/suite.json to .js and .c: byte for byte equal. Three times: with nothing compiled
         yet, again (from its caches), and in a folder with a space and letters that are not ASCII in its path, with packages whose
         paths have more than 260 characters (the current directory itself cannot be so long on Windows)
errors   programs that do not compile: the report that is expected, exit code and text equal, apart from the separators in paths
Each compiler has its own copy of elm-home-difftest (packages, nothing compiled); there is no network."""
import argparse, filecmp, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import e1build
import e1smoke

ROOT = e1build.ROOT
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "900"]
PROGRAMS = ["fibonacci", "bintree", "sievestream", "nbody", "wordfreq"]
ERRORS = {
    "Type": ("TYPE MISMATCH", "module Type exposing (main)\n\nimport Html\n\n\nmain =\n    Html.text (1 + \"é λ\")\n"),
    "Syntax": ("UNFINISHED LET", "module Syntax exposing (main)\n\nmain =\n    let x = 1\n"),
    "Name": ("NAMING ERROR", "module Name exposing (main)\n\nimport Html\nimport Sub.Other\n\n\nmain =\n    Html.text Sub.Other.missing\n"),
    "Import": ("MODULE NOT FOUND", "module Import exposing (main)\n\nimport Html\nimport Sub.Nothing\n\n\nmain =\n    Html.text \"\"\n"),
    "Wrong": ("MODULE NAME MISMATCH", "module Right exposing (main)\n\nimport Html\n\n\nmain =\n    Html.text \"\"\n"),
    "Deep": ("TYPE MISMATCH", "module Deep exposing (main)\n\nimport Html\nimport Sub.Bad\n\n\nmain =\n    Html.text Sub.Bad.x\n"),
}
ERROR_FILES = {"Sub/Other.elm": "module Sub.Other exposing (..)\n\n\nx =\n    1\n", "Sub/Bad.elm": "module Sub.Bad exposing (..)\n\n\nx : String\nx =\n    1\n"}
HELLO = e1smoke.HELLO


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", required=True); ap.add_argument("--ref", required=True); ap.add_argument("--work")
    ap.add_argument("--mingw", default=os.path.join(os.path.dirname(ROOT), "tools", "llvm-mingw-20261202", "bin", "x86_64-w64-mingw32-clang"))
    ap.add_argument("--only", default="layer,version,make,errors")
    a = ap.parse_args()
    work = os.path.abspath(a.work or tempfile.mkdtemp(prefix="winsmoke.")); os.makedirs(work, exist_ok=True)
    only = a.only.split(",")
    count = bad = 0

    def say(ok, text, detail=""):
        nonlocal count, bad
        count += 1; bad += not ok
        print(("ok   " if ok else "FAIL ") + text + ("" if ok or not detail else "\n" + detail[-3000:]), flush=True)

    def dos(path): return "Z:" + path.replace("/", "\\")

    wenv = dict(os.environ, WINEPREFIX=os.path.join(work, "wine"), WINEDEBUG="-all", WINEDLLOVERRIDES="mscoree,mshtml=")
    for k in ("FICUS_HOME", "ELM_HOME", "FICUS_SELFHOST"): wenv.pop(k, None)

    subprocess.run(CAP + ["wineboot", "-i"], env=wenv, capture_output=True, timeout=1000)      # its messages are not ficus.exe's
    subprocess.run(["wineserver", "-w"], env=wenv, capture_output=True, timeout=1000)

    def run(which, args, cwd, home):
        """(exit code, stdout, stderr)"""
        env, cmd = (dict(wenv, ELM_HOME=dos(home)), ["wine", os.path.abspath(a.exe)]) if which == "win" else (e1smoke.env_for(home), [os.path.abspath(a.ref)])
        p = subprocess.run(CAP + cmd + args, cwd=cwd, env=env, capture_output=True, stdin=subprocess.DEVNULL, timeout=1000)
        return p.returncode, p.stdout.decode(errors="replace"), p.stderr.decode(errors="replace")

    def fresh(name):
        return {k: e1smoke.fresh_home(os.path.join(work, name + "-" + k)) for k in ("win", "ref")}

    if "layer" in only:
        d = os.path.join(work, "layer"); shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
        kernel = os.path.join(e1build.TOOL, "kernel")
        p = subprocess.run([a.mingw, "-O1", "-w", "-I" + os.path.join(ROOT, "runtime"), "-I" + kernel, os.path.join(HERE, "wintest.c"), os.path.join(kernel, "t5_win_fs.c"),
                            os.path.join(kernel, "t5_win_proc.c"), "-o", "wintest.exe", "-static", "-lshell32", "-lole32", "-luuid"], cwd=d, capture_output=True, text=True)
        if p.returncode == 0: p = subprocess.run(CAP + ["wine", "wintest.exe"], cwd=d, env=wenv, capture_output=True, text=True, timeout=1000)
        say(p.returncode == 0 and " 0 failed" in p.stdout, "the layer alone (wintest.c)", p.stdout + p.stderr)

    homes = fresh("home")
    if "version" in only:
        for args in (["version"], ["--version"]):
            got = {k: run(k, args, work, homes[k]) for k in homes}
            say(got["win"] == got["ref"], "ficus %s: %s" % (args[0], got["win"][1].split("\n")[0]), repr(got))

    tests = {t["name"]: os.path.normpath(os.path.join(ROOT, "ficus-tests", "runall", t["fic"])) for t in json.load(open(os.path.join(ROOT, "ficus-tests", "runall", "suite.json")))["tests"]}

    def project(where, name):
        d = os.path.join(where, name)
        if name == "hello":
            shutil.rmtree(d, ignore_errors=True); os.makedirs(os.path.join(d, "src"))
            open(os.path.join(d, "src", "Hello.elm"), "w").write(HELLO)
            json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
                       "test-dependencies": {"direct": {}, "indirect": {}}}, open(os.path.join(d, "elm.json"), "w"))
            return d, "src/Hello.elm"
        src = tests[name]; root = os.path.dirname(src)
        while not os.path.exists(os.path.join(root, "elm.json")): root = os.path.dirname(root)
        return e1smoke.copy_project(root, d), os.path.relpath(src, root)

    if "make" in only:
        odd = "naïve λ folder"
        for where, rounds in (("plain", ["cold", "warm"]), (odd, ["in a path with a space and letters, packages in a long one"])):
            if where != "plain": homes = {k: e1smoke.fresh_home(os.path.join(work, "odd home é-" + k, *(["long " + "x" * 90] * 3))) for k in homes}
            for name in ["hello"] + PROGRAMS:
                dirs = {k: project(os.path.join(work, "make-" + k, where), name) for k in homes}
                for r in rounds:
                    for out in ("main.js", "main.c"):
                        got = {k: run(k, ["make", main, "--output=" + out], d, homes[k]) for k, (d, main) in dirs.items()}
                        files = [os.path.join(d, out) for d, _ in dirs.values()]
                        same = all(g[0] == 0 for g in got.values()) and all(map(os.path.exists, files)) and filecmp.cmp(*files, shallow=False)
                        say(same, "%s %s, %s: equal" % (name, out, r), "\n".join("%s exit %d\n%s%s" % (k, *g) for k, g in got.items()))
                        for f in files:
                            if os.path.exists(f): os.remove(f)

    if "errors" in only:
        def plain(text, d):
            """Windows writes \\ in paths, and only there: the programs have none. In JSON it is doubled"""
            text = re.sub('"path":"[^"]*"', lambda m: m.group(0).replace("\\\\", "\\"), text)
            return re.sub("-{2,}", "--", text.replace(dos(d), "DIR").replace(d, "DIR").replace("\\", "/"))
        dirs = {}
        for k in homes:
            d = dirs[k] = os.path.join(work, "errors-" + k); shutil.rmtree(d, ignore_errors=True); os.makedirs(os.path.join(d, "src", "Sub"))
            for f, s in list(ERROR_FILES.items()) + [(m + ".elm", s) for m, (_, s) in ERRORS.items()]: open(os.path.join(d, "src", f), "w").write(s)
            json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": {"elm/core": "1.0.5", "elm/html": "1.0.1"},
                       "indirect": {"elm/json": "1.1.3", "elm/virtual-dom": "1.0.6"}}, "test-dependencies": {"direct": {}, "indirect": {}}}, open(os.path.join(d, "elm.json"), "w"))
        for name, title, args in [(m, t, ["src/%s.elm" % m, "--output=/dev/null"]) for m, (t, _) in ERRORS.items()] + [("a missing file", "FILE NOT FOUND", ["src/None.elm", "--output=x.js"]), ("json report", "TYPE MISMATCH", ["src/Type.elm", "--report=json", "--output=/dev/null"])]:
            got = {k: run(k, ["make"] + args, dirs[k], homes[k]) for k in homes}
            texts = {k: plain(g[2], dirs[k]) for k, g in got.items()}
            say(got["win"][0] == got["ref"][0] != 0 and texts["win"] == texts["ref"] and title in texts["ref"], "error %s: exit code and report equal" % name,
                "\n".join("%s exit %d\n%s" % (k, got[k][0], texts[k][:1400]) for k in got))

    subprocess.run(["wineserver", "-k"], env=wenv, capture_output=True)
    print("winsmoke: %d checks, %d failed" % (count, bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
