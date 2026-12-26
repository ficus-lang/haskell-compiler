#!/usr/bin/env python3
"""ERASE-1 identity: with FIRMIANA_NO_ERASE=1 the C of every program is byte identical to the reference compiler's (the one before ERASE-1).

  python3 firmiana-tests/erase1_identity.py --elm bin/elmficERASE1 --ref bin/elmficPPARSE1 --elm-home H

Programs: the suite and the e1p, effects and effects2 programs (a3b_identity.py's list with --more), effects3, e2review, lazy1, t1a, t1c2, iter,
iterfuse, rangeguard, and the cases of erase1; --rc and --no-rc, --jobs N pairs at once. A program that neither compiles, with the same message, counts as
identical. Without the switch it also counts how many programs' C differs (information)."""
import argparse, glob, json, os, shutil, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import a3b_identity
from subprocess import run

PKGS = {"elm/bytes": "1.0.8", "elm/core": "1.0.5", "elm/json": "1.1.3", "elm/parser": "1.1.0", "elm/random": "1.0.0", "elm/time": "1.0.0", "elm/url": "1.0.0"}
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": PKGS, "indirect": {}},
            "test-dependencies": {"direct": {}, "indirect": {}}}


def programs():
    out = a3b_identity.programs(True)
    for d in ("effects3", "e2review", "lazy1", "t1a", "t1c2", "iter", "iterfuse"):
        out += [(d + "/" + os.path.basename(f), f) for f in sorted(glob.glob(os.path.join(HERE, d, "src", "*.fmn")))]
    for d in ("rangeguard", "erase1"):
        out += [(d + "/" + os.path.basename(f), f) for f in sorted(glob.glob(os.path.join(HERE, d, "cases", "*")))]
    return out


def compile_c(elm, src, mode, home, off):
    work = tempfile.mkdtemp(prefix="e1id-")
    try:
        dst = os.path.join(work, "p"); proj = a3b_identity.project_of(src)
        if os.path.basename(os.path.dirname(src)) == "cases" or proj == "/" or not os.path.exists(os.path.join(proj, "elm.json")):
            os.makedirs(os.path.join(dst, "src")); json.dump(ELM_JSON, open(os.path.join(dst, "elm.json"), "w"))
            first = [l for l in open(src).read().splitlines() if "module " in l][0].split()
            name = first[first.index("module") + 1]
            rel = "src/" + name + os.path.splitext(src)[1]; shutil.copy(src, os.path.join(dst, rel))
        else:
            shutil.copytree(proj, dst, ignore=shutil.ignore_patterns("elm-stuff", "*.c", "*.js", "*.o")); rel = os.path.relpath(src, proj)
        env = dict(os.environ, ELM_HOME=home); env.pop("FIRMIANA_NO_ERASE", None)
        if off: env["FIRMIANA_NO_ERASE"] = "1"
        p = run([elm, "make", rel, "--output=x.c", mode], cwd=dst, env=env, capture_output=True, text=True, timeout=900)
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
            if (r is None) != (e is None): bad += 1; print("DIFF %s %s: erased: %s" % (name, mode, em[:600].replace("\n", " | ")))
            elif r != e: changed += 1
            sys.stdout.flush()
    print("erase1-identity: %d compiles, %d identical, %d refused by both, %d differ; %d change with erasing" % (len(jobs), same, neither, bad, changed))
    sys.exit(1 if bad or not same else 0)


if __name__ == "__main__":
    main()
