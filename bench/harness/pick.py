#!/usr/bin/env python3
"""pick.py -- one case of a made group as a line of a set (BENCH-SET5-REDO).

jsset.py and compileset.py build a whole group of cases at once: ann-nbody, compile-elmc. A line of benchtime.txt names a
group, or one case of it (ann-nbody-wasm, compile-elmc-elm-clean): then the group is built and only that case is timed.
A group's name is the first two words of a case's name.
Tests: python3 -B bench/harness/test_pick.py
"""


def group(name):
    return "-".join(name.split("-")[:2])


def lines(names, built, failed):
    """({line name: [cases]}, the failures that concern these lines). `built` is {group: [cases]}, `failed` [(row, what)]
    as compileset.py lists them. A case that is neither built nor listed as failed is a failure too."""
    groups = {group(n) for n in names}
    listed = {row for row, _ in failed}
    ours = [(row, what) for row, what in failed if row in names or row in groups]
    res = {}
    for name in names:
        g = group(name)
        if name == g:
            res[name] = built.get(g, [])
            ours += [(row, what) for row, what in failed if group(row) == g and row != g and (row, what) not in ours]
            continue
        res[name] = [c for c in built.get(g, []) if c["name"] == name]
        if not res[name] and name not in listed and g not in listed:
            ours.append((name, "no such case in %s" % g))
    return res, ours
