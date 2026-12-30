#!/usr/bin/env python3
"""ITER-b identity: a program without module Iter compiles to the same C as before the slice.

Iter fusion (Firmiana.Mono.KnownIter, the Iter parts of Firmiana.Mono.Known, Firmiana.Mono.IterState) applies only to programs with a clone of
module Iter; the change of Firmiana.Mono.Unbox (ctorFieldClasses: a struct argument in a reference field of a constructor) only where such
an argument meets a worker. The --rc and --no-rc C text of every program below must be byte identical to the reference's (default
bin/elmficITERA1, the ITER-a build). A program that imports Iter is compiled too and listed as "iter" (its text may change).

Programs: the 16 of firmiana-tests/runall/suite.json, the example projects of firmiana-tests/examples.py (NAMES: the module that has `main`),
firmiana-tests/{e1p,effects,effects2}/src/*.fmn.

  python3 firmiana-tests/iterb_identity.py --elm BIN --elm-home H [--ref bin/elmficITERA1] [--jobs 2]
Exit 1 on a difference."""
import argparse, glob, json, os, re, sys, tempfile
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from e1p_identity import compile_c          # noqa: E402  (a fresh copy of the project per compile)
import cnames                           # noqa: E402  (CS-7: names that count through the program, or do not)
import oldnames                         # noqa: E402  (INTEG-37: a reference from before the rename)
import identity_expect                  # noqa: E402
import identity_rules                   # noqa: E402  (INTEG-40C: a refused program is never "identical")
import runtime_cut                      # noqa: E402


def programs():
    suite = json.load(open(os.path.join(HERE, "runall", "suite.json")))
    out = [(t["name"], os.path.normpath(os.path.join(HERE, "runall", t["fmn"]))) for t in suite["tests"]]
    names = eval(re.search(r"^NAMES = (\[.*?\])", open(os.path.join(HERE, "examples.py")).read(), re.M | re.S).group(1))
    for n in names:
        srcs = sorted(glob.glob(os.path.join(HERE, n, "src", "*.fmn")))
        main = [f for f in srcs if re.search(r"^main\b", open(f).read(), re.M)]
        if main: out.append((n, main[0]))
    for d in ("e1p", "effects", "effects2"):
        out += [(d + "/" + os.path.basename(f)[:-4], f) for f in sorted(glob.glob(os.path.join(HERE, d, "src", "*.fmn")))]
    return out


def uses_iter(src):
    d = os.path.dirname(src)
    return any(re.search(r"^import Iter\b", open(f).read(), re.M) for f in glob.glob(os.path.join(d, "*.fmn")) + glob.glob(os.path.join(d, "*.elm")))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--ref", default=os.path.join(HERE, "..", "..", "bin", "elmficITERA1")); ap.add_argument("--jobs", type=int, default=2)
    a = ap.parse_args()
    elm, ref, home = os.path.abspath(a.elm), os.path.abspath(a.ref), os.path.abspath(a.elm_home)
    progs = programs()
    jobs = [(n, src, flags) for n, src in progs for flags in (["--rc"], [])]
    expect = identity_expect.load()      # T1c-3: the intended differences of the branch (firmiana-tests/identity-expect.txt)
    nlisted = 0
    bad = same = it = 0
    with tempfile.TemporaryDirectory(prefix="iterb-id-", dir=os.environ.get("CLAUDE_CODE_TMPDIR")) as tmp:
        def one(job):
            n, src, flags = job
            new, err = compile_c(elm, home, src, flags, {}, tmp)
            old, _ = compile_c(ref, home, src, flags, {}, tmp)
            return job, oldnames.against(ref, new), old, err
        with ThreadPoolExecutor(a.jobs) as ex:
            for (n, src, flags), new, old, err in ex.map(one, jobs):
                tag = "%s %s" % (n, flags[0] if flags else "--no-rc")
                if uses_iter(src): it += 1; print("iter %s: %s" % (tag, "same" if cnames.same(new, old) else "changed"))
                elif new is None and old is None and identity_rules.meant(n, err): same += 1; print("same %s (neither compiles: refused on purpose)" % tag)
                elif new is None and old is None: bad += 1; print("DIFF %s: neither compiles: %s" % (tag, err[-300:]))
                elif cnames.same(new, old): same += 1
                elif new is not None and identity_expect.listed(n, flags[0] if flags else "--no-rc", expect):
                    nlisted += 1; print("listed %s (%s)" % (tag, identity_expect.listed(n, flags[0] if flags else "--no-rc", expect)))
                else: bad += 1; print("DIFF %s%s" % (tag, (": " + err[-300:]) if new is None else ""))
    runtime_cut.report()
    print("iterb-identity: %d compiles of %d programs: %d identical, %d differ, %d with Iter (not compared)%s" % (len(jobs), len(progs), same, bad, it, ", %d listed" % nlisted if nlisted else ""))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
