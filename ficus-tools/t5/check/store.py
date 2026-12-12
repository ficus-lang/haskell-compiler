#!/usr/bin/env python3
"""store.py -- for check.py: the store of the type checker that the translation uses, Type.Store.Persistent, translated with a
script (check/store/Main.hs) that uses all of its operations: the lines of both Haskell stores, Persistent and Mutable, and
those of Ficus must be equal; then a long run with a small stack."""
import glob, os, shutil

import inio

MODULES = ["Main", "Type.Store.Persistent", "Type.Recorder.Key", "AST.Prim.Name"]
ROUNDS = "1000000"


def check(say, run, project, t5, compiler, env, here, root, work, stubs, lib, names):
    """`say`, `run`, `project`: check.py's"""
    r = os.path.join(work, "store"); src = os.path.join(r, "compiler", "src")
    for x in ("builder/src", "src/utils", "terminal/impl", "terminal/src"): os.makedirs(os.path.join(r, x))
    shutil.copytree(os.path.join(here, "store"), src)
    for f in ("Type/Store/Persistent.hs", "Type/Store/Mutable.hs", "Type/Recorder/Key.hs"):
        os.makedirs(os.path.dirname(os.path.join(src, f)), exist_ok=True); shutil.copy(os.path.join(root, "compiler", "src", f), os.path.join(src, f))
    # the package vector is in cabal's store
    version = run(["ghc", "--numeric-version"], r)[1].strip()
    dbs = [x for d in ("~/.cabal/store", "~/.local/state/cabal/store") for x in glob.glob(os.path.expanduser("%s/ghc-%s*/package.db" % (d, version)))]
    ghc = ["ghc", "-v0", "-w", "-O0"] + (["-package-db", dbs[0]] if dbs else []) + ["-package", "containers", "-package", "vector", "-icompiler/src"]
    rc, out = run(ghc + ["-fwrite-ide-info", "-outputdir", "o", "-hiedir=hie", "compiler/src/Main.hs", "-o", "want"], r)
    if rc: print(out)
    open(os.path.join(r, "Mutable.hs"), "w").write(open(os.path.join(src, "Main.hs")).read().replace("Type.Store.Persistent", "Type.Store.Mutable"))
    rc, out = run(ghc + ["-outputdir", "o-mutable", "Mutable.hs", "-o", "want-mutable"], r)
    if rc: print(out)
    want = run(["./want"], r)
    say(want[0] == 0 and want == run(["./want-mutable"], r), "type store: Persistent and Mutable print the same in Haskell (%d lines)" % len(want[1].splitlines()))
    rc, out = run([t5, "translate", "--hie", "hie", "--out", "fic", "--names", names] + MODULES, r)
    say(rc == 0, "type store: everything is mapped")
    if rc: print(out)
    d = project(work, "store-project", [os.path.join(r, "fic"), lib, stubs])
    os.remove(os.path.join(d, "src", "t5-report.txt"))
    inio.kernel(t5, names, os.path.join(d, "src", "Kernel", "IO.fic"), real=True)
    rc, out = run([compiler, "make", "src/Compiler/Main.fic", "--output=main.c"], d, env)
    if rc == 0: rc, out = run(["gcc", "-O1", "-w", "-ffp-contract=off", "main.c", "-o", "main", "-lm", "-lpthread"], d)
    if rc: print(out)
    say(rc == 0 and run(["./main"], d) == want, "type store: C prints what Haskell prints")
    long = inio.result([os.path.join(d, "main"), ROUNDS], d, limit=True) if rc == 0 else None
    say(long == inio.result([os.path.join(r, "want"), ROUNDS], r), "type store: %s rounds with a stack of %d KB" % (ROUNDS, inio.STACK // 1024))
