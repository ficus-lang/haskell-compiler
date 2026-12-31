#!/usr/bin/env python3
"""variant.py -- a row of a morphic program built with a compiler switch, to time what the switch changes
(BENCH-SET5-NONET). Its binaries are layouts of the same names' gaps as the base row's, built from a copy of the project,
so the base row's build is left alone.
Tests: python3 -B bench/harness/test_variant.py
"""
import os, shutil

import layouts

# row: (the row it is a variant of, environment of `fmn make`)
ROWS = {"morphic-rbtree-noreusecall-firmiana": ("morphic-rbtree-firmiana", {"FIRMIANA_NO_REUSE_CALL": "1"})}


def case(name, by_name, opts, elm, out, bench, run):
    """the case of the variant row `name`, its binaries built by run(cmd, cwd); by_name as in gate.py"""
    base, env = ROWS[name]
    prog = base[len("morphic-"):-len("-firmiana")]
    work = os.path.join(out, name)
    for d in (prog, "common"):     # elm.json names ../common/src
        shutil.copytree(os.path.join(bench, "morphic", d), os.path.join(work, d), ignore=shutil.ignore_patterns("elm-stuff"))
    exe = os.path.join(work, prog + "-firmiana")
    proj = os.path.join(work, prog)
    run(["env"] + ["%s=%s" % kv for kv in env.items()] + [elm, "make", "src/Main.fmn", "--optimize", "--output=" + exe], proj)
    exes = layouts.firmiana_layouts(os.path.join(proj, "elm-stuff", "firmiana-native", prog + "-firmiana.c"),
                                    prog + "-firmiana", opts["layouts"], os.path.join(work, "layout"), lambda c: run(c, None))
    return dict(by_name[base][1], name=name, cmd=["{dir}/%s/%s" % (name, prog + "-firmiana")], exes=exes, metric="kernel",
                label="built with " + " ".join("%s=%s" % kv for kv in env.items()), **opts)
