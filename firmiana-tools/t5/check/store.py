#!/usr/bin/env python3
"""store.py -- for check.py: the store of the type checker that the translation uses, kernel/Compiler/Type/Store/Persistent.fmn
(T5-store: flat vectors, written by hand), with a translated script (check/store/Main.hs) that uses all of its operations: the lines
of both Haskell stores, Persistent and Mutable, and those of Firmiana must be equal; then a long run with a small stack, which also
ends in time only if no step copies a vector."""
import os, shutil

import inio
import kernels

MODULES = ["Main", "Type.Store.Persistent", "Type.Recorder.Key", "AST.Prim.Name"]
ROUNDS = "1000000"


def check(say, run, t5, compiler, env, work):
    """`say`, `run`: check.py's; `env`: with kernels.home"""
    here, root, names = kernels.HERE, kernels.ROOT, kernels.NAMES
    r = os.path.join(work, "store"); src = os.path.join(r, "compiler", "src")
    for x in ("builder/src", "src/utils", "terminal/impl", "terminal/src"): os.makedirs(os.path.join(r, x))
    shutil.copytree(os.path.join(here, "store"), src)
    for f in ("Type/Store/Persistent.hs", "Type/Store/Mutable.hs", "Type/Recorder/Key.hs"):
        os.makedirs(os.path.dirname(os.path.join(src, f)), exist_ok=True); shutil.copy(os.path.join(root, "compiler", "src", f), os.path.join(src, f))
    # the package vector is in cabal's store
    ghc = ["ghc", "-v0", "-w", "-O0"] + kernels.packages(run, r) + ["-package", "containers", "-package", "vector", "-icompiler/src"]
    rc, out = run(ghc + ["-fwrite-ide-info", "-outputdir", "o", "-hiedir=hie", "compiler/src/Main.hs", "-o", "want"], r)
    if rc: print(out)
    open(os.path.join(r, "Mutable.hs"), "w").write(open(os.path.join(src, "Main.hs")).read().replace("Type.Store.Persistent", "Type.Store.Mutable"))
    rc, out = run(ghc + ["-outputdir", "o-mutable", "Mutable.hs", "-o", "want-mutable"], r)
    if rc: print(out)
    want = run(["./want"], r)
    say(want[0] == 0 and want == run(["./want-mutable"], r), "type store: Persistent and Mutable print the same in Haskell (%d lines)" % len(want[1].splitlines()))
    rc, out = run([t5, "translate", "--hie", "hie", "--out", "fmn", "--names", names] + MODULES, r)
    say(rc == 0, "type store: everything is mapped")
    if rc: print(out)
    d = kernels.project(os.path.join(work, "store-project"), [os.path.join(r, "fmn")])
    # this program's own Name, not the kernel's
    shutil.copy(os.path.join(r, "fmn", "Compiler", "AST", "Prim", "Name.fmn"), os.path.join(d, "src", "Compiler", "AST", "Prim", "Name.fmn"))
    rc, out = kernels.make(run, compiler, env, d, "Compiler/Main.fmn")
    if rc: print(out)
    say(rc == 0 and run(["./main"], d) == want, "type store: C prints what Haskell prints")
    long = inio.result([os.path.join(d, "main"), ROUNDS], d, limit=True) if rc == 0 else None
    say(long == inio.result([os.path.join(r, "want"), ROUNDS], r), "type store: %s rounds with a stack of %d KB" % (ROUNDS, inio.STACK // 1024))
