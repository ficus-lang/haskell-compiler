#!/usr/bin/env python3
"""ITER-e identity: where the List rewrite table (Firmiana.Mono.ListFuse) rewrites nothing, the C is the same as before the slice.

For every program of firmiana-tests/iterb_identity.py (the 16 suite programs, the example projects, e1p/effects/effects2): --no-rc C equal
to the reference's (the pass runs in counted builds only); --rc with FIRMIANA_LISTFUSE_STATS=1: when no chain is rewritten the C equals
the reference's, else ("fused") the C with FIRMIANA_NO_LISTFUSE=1 must equal
the reference's with FIRMIANA_NO_LISTFUSE=1.

  python3 firmiana-tests/itere_identity.py --elm BIN --elm-home H [--ref bin/elmficITERC1] [--jobs 2]
Exit 1 on a difference."""
import argparse, os, re, sys, tempfile
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from e1p_identity import compile_c          # noqa: E402
import identity_expect                  # noqa: E402
import identity_rules                   # noqa: E402  (INTEG-40C: a refused program is never "identical")
import runtime_cut                      # noqa: E402
from iterb_identity import programs        # noqa: E402
import cnames                           # noqa: E402  (CS-7: names that count through the program, or do not)
import oldnames                        # noqa: E402  (INTEG-37: a reference from before the rename)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--ref", default=os.path.join(HERE, "..", "..", "bin", "elmficITERC1")); ap.add_argument("--jobs", type=int, default=2)
    a = ap.parse_args()
    elm, ref, home = os.path.abspath(a.elm), os.path.abspath(a.ref), os.path.abspath(a.elm_home)
    progs = programs()
    jobs = [(n, src, flags) for n, src in progs for flags in (["--rc"], ["--no-rc"])]
    expect = identity_expect.load()      # T1c-3: the intended differences of the branch (firmiana-tests/identity-expect.txt)
    nlisted = 0
    bad = same = fused = 0
    with tempfile.TemporaryDirectory(prefix="itere-id-", dir=os.environ.get("CLAUDE_CODE_TMPDIR")) as tmp:
        def one(job):
            n, src, flags = job
            new, err = compile_c(elm, home, src, flags, {"FIRMIANA_LISTFUSE_STATS": "1"}, tmp)
            old, _ = compile_c(ref, home, src, flags, {}, tmp)
            m = re.search(r"FIRMIANA_LISTFUSE_STATS: (\d+)", err)
            k = int(m.group(1)) if m else 0
            off = compile_c(elm, home, src, flags, {"FIRMIANA_NO_LISTFUSE": "1"}, tmp)[0] if k else None
            if k: old = compile_c(ref, home, src, flags, {"FIRMIANA_NO_LISTFUSE": "1"}, tmp)[0]   # a reference since ITER-e fuses too
            return job, oldnames.against(ref, new), old, oldnames.against(ref, off), k, err
        with ThreadPoolExecutor(a.jobs) as ex:
            for (n, src, flags), new, old, off, k, err in ex.map(one, jobs):
                tag = "%s %s" % (n, flags[0])
                why = identity_expect.listed(n, flags[0], expect)
                if k and not cnames.same(off, old) and off is not None and why: nlisted += 1; fused += 1; print("listed %s: %d chains (%s)" % (tag, k, why))     # INTEG-28: still a fused program: the count of fused programs (expected >=7) must not fall to 0 because RT-PERF2 4 lists their off C (List.reverse kernel)
                elif k:
                    fused += 1
                    if off is not None and cnames.same(off, old): print("fused %s: %d chains; FIRMIANA_NO_LISTFUSE=1 identical" % (tag, k))
                    else: bad += 1; print("DIFF %s: %d chains, FIRMIANA_NO_LISTFUSE=1 not identical" % (tag, k))
                elif new is None and old is None and identity_rules.meant(n, err): same += 1; print("same %s (neither compiles: refused on purpose)" % tag)
                elif new is None and old is None: bad += 1; print("DIFF %s: neither compiles: %s" % (tag, err[-300:]))
                elif cnames.same(new, old): same += 1
                elif new is not None and why:
                    nlisted += 1; print("listed %s (%s)" % (tag, why))
                else: bad += 1; print("DIFF %s%s" % (tag, (": " + err[-300:]) if new is None else ""))
    runtime_cut.report()
    print("itere-identity: %d compiles of %d programs: %d identical, %d fused (identical with FIRMIANA_NO_LISTFUSE=1), %d differ%s"
          % (len(jobs), len(progs), same, fused, bad, ", %d listed" % nlisted if nlisted else ""))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
