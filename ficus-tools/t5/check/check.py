#!/usr/bin/env python3
"""check.py COMPILER [--t5 EXE] [--hie DIR] [--work DIR] -- the pilot modules of t5, from the root of the compiler:
1. the full translation of a module with UNMAPPED or PENDING parts must not compile, one without must;
2. the subset (unmapped parts left out, listed in the report) must compile to JavaScript and to C;
3. check/Main.fic on the subset must print what check/Main.hs prints on the Haskell modules, from both;
4. check/rules/Rules.hs, one use of every implemented rule and the laziness traps, translated completely: same output."""
import argparse, json, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)
ROOT = os.path.dirname(os.path.dirname(TOOL))
sys.path.insert(0, os.path.join(ROOT, "ficus-tests", "attach"))
import mkhome

PILOT = ["Data.Index", "Data.NonEmptyList", "Data.OneOrMore", "Data.Bag"]

# stand-ins for modules that are not translated yet, so that a rejection comes from the UNMAPPED marker and not from an import
STUBS = {"Compiler/Bytes/Decode.fic": "module Compiler.Bytes.Decode exposing (..)\n\n\ntype Decoder a\n    = Decoder a\n",
         "Compiler/Bytes/Encode.fic": "module Compiler.Bytes.Encode exposing (..)\n\n\nint : Int -> Int\nint n =\n    n\n"}


def run(cmd, cwd, env=None):
    p = subprocess.run(cmd, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=900)
    return p.returncode, p.stdout


def project(work, name, sources):
    d = os.path.join(work, name)
    shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    for s in sources: shutil.copytree(s, os.path.join(d, "src"), dirs_exist_ok=True)
    json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
               "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
               "test-dependencies": {"direct": {}, "indirect": {}}}, open(os.path.join(d, "elm.json"), "w"))
    return d


def logged(out):
    """the text of the one Debug.log line"""
    for l in out.splitlines():
        if l.startswith("T5: "): return json.loads(l[4:])
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("compiler"); ap.add_argument("--t5")
    ap.add_argument("--hie", default=os.path.join(ROOT, "dist-newstyle", "t5-hie"))
    ap.add_argument("--work", default=os.path.join(ROOT, "dist-newstyle", "t5-check"))
    a = ap.parse_args()
    t5 = a.t5 or run(["cabal", "list-bin", "exe:t5"], TOOL)[1].strip()
    compiler = os.path.abspath(a.compiler)
    shutil.rmtree(a.work, ignore_errors=True); os.makedirs(a.work)
    home = os.path.join(a.work, "home"); mkhome.make(home)
    env = dict(os.environ, ELM_HOME=home)
    bad = 0

    def say(ok, text):
        nonlocal bad
        bad += not ok
        print(("ok    " if ok else "FAIL  ") + text)

    full, sub, lib = os.path.join(a.work, "full"), os.path.join(a.work, "subset"), os.path.join(TOOL, "lib")
    rc, out = run([t5, "translate", "--hie", a.hie, "--out", full] + PILOT, ROOT)
    print(out, end="")
    holes = {l.split(":")[0]: (" 0 UNMAPPED, 0 PENDING" not in l) for l in out.splitlines() if "declarations" in l}
    rc, out = run([t5, "translate", "--hie", a.hie, "--out", sub, "--lib", lib, "--subset"] + PILOT, ROOT)
    print(out, end="")

    # each module alone, next to the subset's other modules
    for m in PILOT:
        f = "Compiler/" + m.replace(".", "/") + ".fic"
        d = project(a.work, "one-" + m, [sub, lib])
        shutil.copy(os.path.join(full, f), os.path.join(d, "src", f))
        for path, text in STUBS.items():
            os.makedirs(os.path.dirname(os.path.join(d, "src", path)), exist_ok=True)
            open(os.path.join(d, "src", path), "w").write(text)
        rc, out = run([compiler, "make", "src/" + f, "--output=/dev/null"], d, env)
        marker = "T5_UNMAPPED" in out.upper()
        ok = marker and rc != 0 if holes[m] else rc == 0
        say(ok, "%s: full translation %s" % (m, "compiles" if rc == 0 else "is rejected" + (" at the UNMAPPED marker" if marker else "")))
        if not ok: print(out)

    want = run(["ghc", "-v0", "-O0", "-package", "bytestring", "-i" + ":".join(os.path.join(ROOT, d) for d in ("compiler/src", "src/utils")),
                "-outputdir", os.path.join(a.work, "hs"), os.path.join(HERE, "Main.hs"), "-o", os.path.join(a.work, "want")], ROOT)
    if want[0]: print(want[1])
    expected = run([os.path.join(a.work, "want")], ROOT)[1].rstrip("\n")

    d = project(a.work, "subset-project", [sub, lib])
    shutil.copy(os.path.join(HERE, "Main.fic"), os.path.join(d, "src"))
    rc, out = run([compiler, "make", "src/Main.fic", "--output=main.js"], d, env)
    refused = "does not support derived attached functions yet" in out
    say(rc == 0 or refused, "subset to JavaScript: " + ("refused, `derive` is C only so far (known limit of the compiler)" if refused else "compiles"))
    if rc and not refused: print(out)
    elif rc == 0:
        got = logged(run(["node", "-e", "require('./main.js').Elm.Main.init()"], d)[1])
        say(got == expected, "JavaScript prints what Haskell prints (%d lines)" % len(expected.splitlines()))
        if got != expected: print("--- haskell\n%s\n--- ficus\n%s" % (expected, got))
    rc, out = run([compiler, "make", "src/Main.fic", "--output=main.c"], d, env)
    say(rc == 0, "subset compiles to C")
    if rc: print(out)
    else:
        rc, out = run(["gcc", "-O1", "-w", "-ffp-contract=off", "main.c", "-o", "main", "-lm", "-lpthread"], d)
        if rc: print(out[:3000])
        got = logged(run(["./main"], d)[1]) if rc == 0 else ""
        say(got == expected, "C prints what Haskell prints")
        if rc == 0 and got != expected: print("--- haskell\n%s\n--- ficus\n%s" % (expected, got))

    # 4. the rules fixture: a small source tree of its own, with its own HIE file
    r = os.path.join(a.work, "rules"); src = os.path.join(r, "compiler", "src")
    for x in ("compiler/src", "builder/src", "src/utils", "terminal/impl", "terminal/src"): os.makedirs(os.path.join(r, x))
    for f in ("Rules.hs", "Main.hs"): shutil.copy(os.path.join(HERE, "rules", f), src)
    rc, out = run(["ghc", "-v0", "-O0", "-icompiler/src", "-fwrite-ide-info", "-outputdir", "o", "-hiedir=hie", "compiler/src/Main.hs", "-o", "want"], r)
    if rc: print(out)
    expected = run(["./want"], r)[1].rstrip("\n")
    rc, out = run([t5, "translate", "--hie", "hie", "--out", "fic", "--names", os.path.join(TOOL, "t5-names.tsv"), "Rules"], r)
    say(rc == 0, "rules fixture: everything is mapped")
    if rc: print(out + open(os.path.join(r, "fic", "t5-report.txt")).read())
    d = project(a.work, "rules-project", [os.path.join(r, "fic"), lib])
    os.remove(os.path.join(d, "src", "t5-report.txt"))
    shutil.copy(os.path.join(HERE, "rules", "Main.fic"), os.path.join(d, "src"))
    rc, out = run([compiler, "make", "src/Main.fic", "--output=main.c"], d, env)
    if rc: print(out)
    if rc == 0: rc, out = run(["gcc", "-O1", "-w", "-ffp-contract=off", "main.c", "-o", "main", "-lm", "-lpthread"], d)
    try: got = logged(run(["timeout", "20", "./main"], d)[1]) if rc == 0 else ""
    except Exception as e: got = str(e)
    say(got == expected, "rules fixture: C prints what Haskell prints (%d lines)" % len(expected.splitlines()))
    if rc == 0 and got != expected:
        for x, y in zip(expected.split("\n"), got.split("\n")):
            if x != y: print("  haskell %s\n  ficus   %s" % (x, y))
        if not got: print("  no output (a value that Haskell does not evaluate was evaluated?)")
    print("%d failed" % bad)
    return bad != 0


if __name__ == "__main__":
    sys.exit(main())
