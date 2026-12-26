#!/usr/bin/env python3
"""WASM-yield: the wasm-ports cases of firmiana-tests/wasmports/run.py (e2, e3, wm: reactors under node against the elm0193 goldens)
with FMN_WASM_YIELD_STEPS=1 in every case's environment: each call into the program runs at most one step, so every queued step
crosses a macrotask and every port send, timer and host answer meets queued work (held by the shim). The goldens must still hold.

Except where the host's own synchronous lines interleave with the program's (RELAXED): a send that meets queued work is delivered
after it, so its port output comes after the host script's next lines (in Elm no host code can run while the drain works; with the
default budget these cases are equal, see wasmports/run.py). There stderr and the exit status must be equal, the host's stdout
lines equal and in order, and the program's port lines (`name: "..."`) in Elm's order (a prefix: a runner may exit on a failure
before the held sends are delivered).
Same arguments as wasmports/run.py (--elm, --elm-home, --only, -j)."""
import importlib.util, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("wasmports_run", os.path.join(os.path.dirname(HERE), "wasmports", "run.py"))
RUN = importlib.util.module_from_spec(spec); spec.loader.exec_module(RUN)
RELAXED = {"e3-errors", "e3-errors_runner"}
PORT_LINE = re.compile(r'^\w+: "')


class Relaxed(str):
    """the expected stdout of a RELAXED case: `out == want` (Python tries this subclass's __eq__ first) applies the rule above"""
    def __eq__(self, other):
        split = lambda t: ([l for l in t.splitlines() if PORT_LINE.match(l)], [l for l in t.splitlines() if not PORT_LINE.match(l)])
        (pw, hw), (pg, hg) = split(str(self)), split(str(other))
        return hg == hw and pw[:len(pg)] == pg
    __ne__ = lambda self, other: not self.__eq__(other)
    __hash__ = str.__hash__


def steps1(c):
    n, proj, prog, env, want = c
    if n in RELAXED:
        want = (want[0], Relaxed(want[1])) + tuple(want[2:])
    return (n + "@steps1", proj, prog, dict(env, FMN_WASM_YIELD_STEPS="1"), want)


_cases = RUN.cases
RUN.cases = lambda tmp: [steps1(c) for c in _cases(tmp)]
sys.exit(RUN.main())
