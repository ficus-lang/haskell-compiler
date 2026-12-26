#!/usr/bin/env python3
"""measure5.py --dir DIR [--rounds 5] [--cpu 3] [--only a,b]: CR-1 against the base on the state-function programs, closure-maybe
and the Morphic parser ports. Each program is made with BASE and NEW, built with gcc -O2, and run ROUNDS times, base and new in
turn, pinned to one CPU: user space cycles and instructions and elapsed seconds, the median of each. The outputs must be equal
(and equal expected.txt where the program has one). DIR/result.json has every run. Run it inside one memory-capped scope:
    systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 1800 python3 bench/clo-ret/measure5.py --dir DIR"""
import argparse, json, os, shutil, statistics, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import case_lib
ROOT = os.path.dirname(os.path.dirname(HERE))
WORK = os.path.dirname(ROOT)
SAMPLES = os.path.join(WORK, "bench", "ref", "morphic", "src", "samples", "sample-input")
MORPHIC = os.path.join(ROOT, "bench", "morphic")

# name: (source directory, stdin: repetitions and input file, or None)
CASES = {
    "state": (os.path.join(HERE, "state"), None),
    "record": (os.path.join(HERE, "record"), None),
    "closure-maybe": (os.path.join(WORK, "bench", "notes", "repro", "closure-maybe"), None),
    "calc": (os.path.join(MORPHIC, "calc"), (200, "calc_exprs.txt")),
    "parse_json": (os.path.join(MORPHIC, "parse_json"), (10, "citm_catalog.json")),
    # the same with `case` for Maybe.andThen and Maybe.map in the parser library (case_lib.py)
    "calc-case": (os.path.join(MORPHIC, "calc"), (200, "calc_exprs.txt")),
    "parse_json-case": (os.path.join(MORPHIC, "parse_json"), (10, "citm_catalog.json")),
    "lisp": (os.path.join(MORPHIC, "lisp"), (30, "lisp-interpreter.lisp")),
    "unify": (os.path.join(MORPHIC, "unify"), (1, "unify_problems.txt")),
    "calc-adapted": (os.path.join(MORPHIC, "calc-adapted"), (200, "calc_exprs.txt")),
    "parse_json-adapted": (os.path.join(MORPHIC, "parse_json-adapted"), (10, "citm_catalog.json")),
}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", required=True)
    ap.add_argument("--rounds", type=int, default=5)
    ap.add_argument("--cpu", default="3")
    ap.add_argument("--only")
    ap.add_argument("--base", default=os.path.join(WORK, "bin", "elmficH20e8e885"))
    ap.add_argument("--new", default=os.path.join(WORK, "bin", "elmficCR1"))
    a = ap.parse_args()
    out = os.path.abspath(a.dir); os.makedirs(out, exist_ok=True)
    if not os.path.isdir(os.path.join(out, "home", "0.19.3")):
        os.makedirs(os.path.join(out, "home"), exist_ok=True)
        subprocess.run(["cp", "-r", "--reflink=auto", os.path.join(WORK, "elm-home-difftest", "0.19.3"), os.path.join(out, "home")], check=True)
    env = dict(os.environ, ELM_HOME=os.path.join(out, "home")); env.pop("FIRMIANA_HOME", None)
    sides = (("base", a.base), ("new", a.new))
    results = {}
    for name in (a.only.split(",") if a.only else CASES):
        src, stdin = CASES[name]
        d = os.path.join(out, name); shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
        shutil.copytree(os.path.join(MORPHIC, "common"), os.path.join(d, "common"))
        if name.endswith("-case"): case_lib.edit(os.path.join(d, "common"))
        proj = os.path.join(d, "project"); os.makedirs(proj)
        shutil.copy(os.path.join(src, "elm.json"), proj)
        shutil.copytree(os.path.join(src, "src"), os.path.join(proj, "src"))
        input_path = os.path.join(d, "stdin")
        with open(input_path, "wb") as f:
            if stdin:
                with open(os.path.join(SAMPLES, stdin[1]), "rb") as g:
                    f.write(b"%d\n" % stdin[0] + g.read() + (b"" if name == "lisp" else b"\n"))
        for side, compiler in sides:
            c = os.path.join(d, side + ".c")
            p = subprocess.run([compiler, "make", "src/Main.fmn", "--optimize", "--output=" + c], cwd=proj, env=env, capture_output=True)
            if p.returncode: sys.exit("%s: make (%s): %s" % (name, side, p.stderr.decode()[-3000:]))
            subprocess.run(["gcc", "-std=c99", "-ffp-contract=off", "-O2", "-mpopcnt", c, "-o", os.path.join(d, side), "-lm"], check=True)
        texts = [open(os.path.join(d, s + ".c"), errors="replace").read() for s, _ in sides]
        r = {"same_c": texts[0] == texts[1], "tested_calls": texts[1].count("->rsig == "), "base": [], "new": []}
        outputs = {}
        expected = os.path.join(src, "expected.txt")
        for k in range(a.rounds):
            for side, _ in sides:
                stat = os.path.join(d, side + ".perf")
                got = os.path.join(d, side + ".out")
                with open(input_path, "rb") as i, open(got, "wb") as o:
                    t0 = time.monotonic()
                    p = subprocess.run(["perf", "stat", "-x,", "-e", "cycles:u,instructions:u", "-o", stat, "--",
                                        "taskset", "-c", a.cpu, os.path.join(d, side)], stdin=i, stdout=o)
                    secs = time.monotonic() - t0
                if p.returncode: sys.exit("%s: %s exit %d" % (name, side, p.returncode))
                run = {"seconds": secs, "load": os.getloadavg()[0]}
                for line in open(stat):
                    f = line.split(",")
                    if len(f) > 2 and f[2] in ("cycles:u", "instructions:u"): run[f[2]] = int(f[0])
                r[side].append(run)
                outputs[side] = open(got, "rb").read()
        if outputs["base"] != outputs["new"]: sys.exit(name + ": the outputs differ")
        if os.path.exists(expected) and outputs["new"] != open(expected, "rb").read(): sys.exit(name + ": not the expected output")
        results[name] = r
        med = lambda side, key: statistics.median(x[key] for x in r[side])
        print("%-20s cycles %7.3f -> %7.3f G  instr %7.3f -> %7.3f G  seconds %6.3f -> %6.3f  load %.1f  tested calls %d%s" % (
            name, med("base", "cycles:u") / 1e9, med("new", "cycles:u") / 1e9, med("base", "instructions:u") / 1e9,
            med("new", "instructions:u") / 1e9, med("base", "seconds"), med("new", "seconds"),
            statistics.median(x["load"] for x in r["base"] + r["new"]), r["tested_calls"], "  (same C)" if r["same_c"] else ""), flush=True)
    json.dump(results, open(os.path.join(out, "result.json"), "w"), indent=1)


if __name__ == "__main__":
    main()
