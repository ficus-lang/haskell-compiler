#!/usr/bin/env python3
"""check.py COMPILER [--t5 EXE] [--hie DIR] [--work DIR] -- the pilot modules of t5, from the root of the compiler:
1. the full translation of a module with UNMAPPED or PENDING parts must not compile, one without must;
2. the subset (unmapped parts left out, listed in the report) must compile to JavaScript and to C;
3. check/Main.fic on the subset must print what check/Main.hs prints on the Haskell modules, from both;
4. check/rules, one use of every implemented rule and the laziness traps, translated completely: same output;
   check/io, a whole program in IO (inio.py); check/file, the system and the module File (files.py); check/doc, Kernel.Doc (docs.py); check/store, the store of
   the type checker (store.py): these with the hand-written kernels (kernels.py).
With --all also, over every module of the compiler:
5. the declarations that are fully mapped, with all they use, compile (alone, and with the kernels' types);
6. all fully mapped declarations have the types their Haskell had: what they use and t5 cannot map yet is assumed,
   a name with its type and no body (check/assumed)."""
import argparse, json, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)
ROOT = os.path.dirname(os.path.dirname(TOOL))
sys.path.insert(0, os.path.join(ROOT, "ficus-tests", "attach")); sys.path.insert(0, HERE)
import mkhome
import docs
import files as system
import inio
import kernels
import store

PILOT = ["Data.Index", "Data.NonEmptyList", "Data.OneOrMore", "Data.Bag"]
FIXTURE = ["Rules", "Strings", "Kinds", "Monads", "Names", "NameUse", "Maps", "Lists", "Numbers", "Chars", "Empty", "Paths", "ShowTypes", "Shows"]

# types only: the kernels and Bytes.Decode / Bytes.Encode, which are not translated yet
STUBS = os.path.join(HERE, "stubs")

# the package module that T5.Integer uses, as a source file
BIGINT = os.path.join(ROOT, "core-packages", "cmditch", "elm-bigint", "BigInt.fic")


def run(cmd, cwd, env=None):
    p = subprocess.run(cmd, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=900)
    return p.returncode, p.stdout


def project(work, name, sources):
    d = os.path.join(work, name)
    shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    for s in sources: shutil.copytree(s, os.path.join(d, "src"), dirs_exist_ok=True)
    shutil.copy(BIGINT, os.path.join(d, "src"))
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
    ap.add_argument("--all", action="store_true")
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
        d = project(a.work, "one-" + m, [STUBS, sub, lib])
        shutil.copy(os.path.join(full, f), os.path.join(d, "src", f))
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
    for f in FIXTURE + ["Main"]: shutil.copy(os.path.join(HERE, "rules", f + ".hs"), src)
    # the compiler's own, as the rules know them by their names
    for f in ("Crash.hs", "Data/Map/Utils.hs"):
        to = os.path.join(r, "src", "utils", f); os.makedirs(os.path.dirname(to), exist_ok=True); shutil.copy(os.path.join(ROOT, "src", "utils", f), to)
    rc, out = run(["ghc", "-v0", "-w", "-O0", "-package", "mtl", "-package", "text", "-package", "containers", "-package", "filepath", "-package", "template-haskell", "-icompiler/src:src/utils", "-fwrite-ide-info", "-outputdir", "o", "-hiedir=hie", "compiler/src/Main.hs", "-o", "want"], r)
    if rc: print(out)
    expected = run(["./want"], r)[1].rstrip("\n")
    rc, out = run([t5, "translate", "--hie", "hie", "--out", "fic", "--names", os.path.join(TOOL, "t5-names.tsv")] + FIXTURE, r)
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
    # R23: a whole program
    program = (say, run, t5, compiler, dict(env, ELM_HOME=kernels.home(a.work)), a.work)
    inio.check(*program)
    # T5-K2: the system, and File
    system.check(*program)
    docs.check(*program)
    # T5-A4: the store of the type checker
    store.check(*program)
    # 5. and 6. every module of the compiler
    if a.all:
        stubs, assumed = os.path.join(STUBS, "Kernel"), os.path.join(HERE, "assumed")
        for name, typed, assume in [("mapped", False, False), ("mapped-kernels", True, False), ("assumed", True, True)]:
            w = os.path.join(a.work, "all-" + name); wlib = os.path.join(w, "lib"); wout = os.path.join(w, "out")
            shutil.copytree(os.path.join(lib, "T5"), os.path.join(wlib, "T5"))
            names = os.path.join(TOOL, "t5-names.tsv"); more = []
            if typed:
                shutil.copytree(stubs, os.path.join(wlib, "Kernel"))
                inio.kernel(t5, names, os.path.join(wlib, "Kernel", "IO.fic"))
                for f in ("Doc.fic", "Ansi.fic"): shutil.copy(os.path.join(kernels.KERNEL, "Kernel", f), os.path.join(wlib, "Kernel"))
            if assume:
                shutil.copy(os.path.join(assumed, "T5Assumed.fic"), wlib)
                more = ["--assume"]
            rc, out = run([t5, "translate", "--hie", a.hie, "--out", wout, "--lib", wlib, "--names", names, "--subset"] + more + ["all", "+RTS", "-M6g"], ROOT)
            counts = [l for l in out.splitlines() if "names) kept" in l or "fully mapped" in l]
            d = project(a.work, "all-" + name + "-project", [wout, wlib]); src = os.path.join(d, "src")
            if assume:
                # the string types are String for their users (decision 7)
                run([sys.executable, os.path.join(assumed, "string_names.py"), "Compiler/AST/Prim/Operator.fic", "Compiler/String.fic:String", "Compiler/AST/Prim/TypeName.fic", "Compiler/AST/Prim/Name.fic", "Compiler/AST/Prim/Module.fic"], src)
                print(run([sys.executable, os.path.join(assumed, "held.py"), "."], src)[1], end="")
            files = []
            for p, _, fs in os.walk(src):
                for f in fs:
                    q = os.path.join(p, f)
                    if f.endswith(".fic"): files.append(os.path.relpath(q, d))
                    else: os.remove(q)
            # C: for JavaScript some functions take minutes (check/issues/let-time)
            mods = sorted(f[4:-4].replace("/", ".") for f in files)
            open(os.path.join(src, "Main.fic"), "w").write("module Main exposing (main)\n\n%s\n\n\nmain : Program () () ()\nmain =\n    Platform.worker { init = \\_ -> ( (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }\n" % "\n".join("import " + m for m in mods))
            rc, out = run([compiler, "make", "src/Main.fic", "--output=main.c"], d, env)
            say(rc == 0, "all modules, %s: %s; %d files compile" % (name, ", ".join(counts), len(files)))
            if rc: print(out[-6000:])
    print("%d failed" % bad)
    return bad != 0


if __name__ == "__main__":
    sys.exit(main())
