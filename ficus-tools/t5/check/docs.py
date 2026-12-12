#!/usr/bin/env python3
"""docs.py -- check/doc for check.py: the program of Kernel.Doc beside ansi-wl-pprint; stdout, stderr and the exit code."""
import os
import inio, kernels

RUNS = [["written"], ["random", "1", "3000"], ["pieces"], ["streams"], ["other"]]
LONG = "100000"
PACKAGES = ["ansi-wl-pprint-0.6.9", "ansi-terminal-types-0.11.5"]


def check(say, run, t5, compiler, env, work):
    """`env`: with kernels.home"""
    both = kernels.program(say, run, t5, compiler, env, work, "doc", {os.path.join(kernels.HERE, "doc", "Main.hs"): "compiler/src/Main.hs"}, PACKAGES, ["Main"])
    if both is None: return
    bad = lines = 0
    for args in RUNS + [["long", LONG]]:
        want, got = (inio.result([p] + args, work, limit=p == both[1] and args[0] == "long") for p in both)
        lines += want[0].count("\n")
        if want == got: continue
        bad += 1
        print("  %s: exit %s and %s" % (" ".join(args), want[2], got[2]))
        for w, g in zip(want[:2], got[:2]):
            for x, y in [(x, y) for x, y in zip(w.split("\n") + [""], g.split("\n") + [""]) if x != y][:6]: print("    haskell %r\n    ficus   %r" % (x[:200], y[:200]))
    say(not bad, "Doc program: output as that of ansi-wl-pprint (%d lines, 9 widths, with colors and plain; %s entries with a stack of %d KB)" % (lines, LONG, inio.STACK // 1024))
