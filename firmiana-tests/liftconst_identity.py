#!/usr/bin/env python3
"""LIFT-const identity: with FIRMIANA_NO_LIFT=1 the C of every program is byte identical to the reference compiler's (the one before LIFT-const).

  python3 firmiana-tests/liftconst_identity.py --elm bin/elmficLIFT1 --ref bin/elmficERASE1 --elm-home H [--jobs 2] [--only TEXT]

Programs: those of erase1_identity.py (the suite, e1p, effects, effects2, effects3, e2review, lazy1, t1a, t1c2, iter, iterfuse, rangeguard,
erase1) and the cases of liftconst; --rc and --no-rc. A program that neither compiles, with the same message, counts as identical. Without
the switch it also counts how many programs' C changes with lifting (information)."""
import argparse, glob, json, os, shutil, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
from subprocess import run
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import a3b_identity, erase1_identity  # noqa: E402

CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "900"]


def programs():
    return erase1_identity.programs() + [("liftconst/" + os.path.basename(f), f) for f in sorted(glob.glob(os.path.join(HERE, "liftconst", "cases", "*")))]


def compile_c(elm, src, mode, home, off):
    work = tempfile.mkdtemp(prefix="lcid-")
    try:
        dst = os.path.join(work, "p"); proj = a3b_identity.project_of(src)
        if os.path.basename(os.path.dirname(src)) == "cases" or proj == "/" or not os.path.exists(os.path.join(proj, "elm.json")):
            os.makedirs(os.path.join(dst, "src")); json.dump(erase1_identity.ELM_JSON, open(os.path.join(dst, "elm.json"), "w"))
            first = [l for l in open(src).read().splitlines() if "module " in l][0].split()
            name = first[first.index("module") + 1]
            rel = "src/" + name + os.path.splitext(src)[1]; shutil.copy(src, os.path.join(dst, rel))
        else:
            shutil.copytree(proj, dst, ignore=shutil.ignore_patterns("elm-stuff", "*.c", "*.js", "*.o")); rel = os.path.relpath(src, proj)
        env = dict(os.environ, ELM_HOME=home); env.pop("FIRMIANA_NO_LIFT", None)
        if off: env["FIRMIANA_NO_LIFT"] = "1"
        p = run(CAP + [elm, "make", rel, "--output=x.c", mode], cwd=dst, env=env, capture_output=True, text=True)
        out = os.path.join(dst, "x.c")
        return (open(out, encoding="utf-8", errors="replace").read() if p.returncode == 0 else None), p.stderr[p.stderr.find("-- "):][:2000]
    finally:
        shutil.rmtree(work, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--ref", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--jobs", type=int, default=2); ap.add_argument("--only", default="")
    a = ap.parse_args()
    elm, ref, home = (os.path.abspath(x) for x in (a.elm, a.ref, a.elm_home))
    jobs = [(n, s, m) for n, s in programs() for m in ("--rc", "--no-rc") if not a.only or a.only in n]

    def one(job):
        name, src, mode = job
        return job, compile_c(ref, src, mode, home, False), compile_c(elm, src, mode, home, True), compile_c(elm, src, mode, home, False)

    same = bad = neither = changed = 0
    with ThreadPoolExecutor(a.jobs) as pool:
        for (name, src, mode), (r, rm), (o, om), (e, em) in pool.map(one, jobs):
            if r is None and o is None and rm == om: neither += 1
            elif r is not None and r == o: same += 1
            else: bad += 1; print("DIFF %s %s: %s" % (name, mode, "" if r and o else (rm if r is None else om)[:400].replace("\n", " | ")))
            if (r is None) != (e is None): bad += 1; print("DIFF %s %s: lifted: %s" % (name, mode, em[:600].replace("\n", " | ")))
            elif r != e: changed += 1
            sys.stdout.flush()
    print("liftconst-identity: %d compiles, %d identical, %d refused by both, %d differ; %d change with lifting" % (len(jobs), same, neither, bad, changed))
    sys.exit(1 if bad or not same else 0)


if __name__ == "__main__":
    main()
