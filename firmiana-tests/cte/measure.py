#!/usr/bin/env python3
"""measure.py -- H22-1: the build time cost of the evaluator (FIRMIANA_CTE_STATS=1) and the dry run check on whole programs.

For each program (a directory with elm.json, and the main file relative to it): `make --output=x.c` without and with
FIRMIANA_CTE_STATS=1, the best of --rounds wall times each, the C byte for byte equal, and the evaluator's summary line (values,
stuck, steps) and its stuck reasons.

  python3 firmiana-tests/cte/measure.py --elm BIN --elm-home DIR [--rounds 3] [--work DIR] [--suite targets/suite.json] [DIR:MAIN ...]
With --suite: every distinct program of the acceptance suite (targets/elm, as suite.json names them)."""
import argparse, collections, json, os, re, shutil, subprocess, sys, tempfile, time

CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "1800"]


def make(elm, d, main, env, stats):
    e = dict(env)
    if stats:
        e["FIRMIANA_CTE_STATS"] = "1"
    t0 = time.time()
    p = subprocess.run(CAP + [elm, "make", main, "--output=" + ("with.c" if stats else "without.c")], cwd=d, env=e, capture_output=True, text=True)
    return p.returncode, p.stderr, time.time() - t0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", required=True)
    ap.add_argument("--rounds", type=int, default=3)
    ap.add_argument("--work", default="")
    ap.add_argument("--suite", default="")
    ap.add_argument("progs", nargs="*")
    a = ap.parse_args()
    progs = []
    if a.suite:
        base = os.path.join(os.path.dirname(os.path.abspath(a.suite)), "elm")
        seen = set()
        for t in json.load(open(a.suite))["tests"]:
            k = (t["elm"]["dir"], t["elm"]["main"])
            if k not in seen:
                seen.add(k)
                progs.append((os.path.join(base, k[0]), k[1]))
    for p in a.progs:
        d, m = p.split(":", 1)
        progs.append((os.path.abspath(d), m))
    work = a.work or tempfile.mkdtemp(prefix="ctem-", dir=os.environ.get("TMPDIR"))
    env = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}
    env["ELM_HOME"] = a.elm_home
    tot0 = tot1 = 0.0
    bad = 0
    reasons = collections.Counter()
    for src, mainf in progs:
        name = os.path.basename(src.rstrip("/"))
        d = os.path.join(work, name)
        shutil.rmtree(d, ignore_errors=True)
        shutil.copytree(src, d, ignore=shutil.ignore_patterns("elm-stuff", "*.js", "*.c"))
        ej = os.path.join(d, "elm.json")
        text = re.sub(r'"elm-version": "0\.19\.[0-9]"', '"elm-version": "0.19.3"', open(ej).read())
        open(ej, "w").write(text)
        rc, err, _ = make(a.elm, d, mainf, env, False)       # warm the package and module caches
        if rc:
            print("FAIL %s: %s" % (name, err[-400:])); bad += 1; continue
        t0 = min(make(a.elm, d, mainf, env, False)[2] for _ in range(a.rounds))
        runs = [make(a.elm, d, mainf, env, True) for _ in range(a.rounds)]
        t1 = min(r[2] for r in runs)
        err = runs[0][1]
        same = open(os.path.join(d, "with.c"), "rb").read() == open(os.path.join(d, "without.c"), "rb").read()
        summ = next((l.split("summary ", 1)[1] for l in err.splitlines() if l.startswith("FIRMIANA_CTE_STATS: summary")), "?")
        summ = re.sub(r" budgets .*", "", summ)
        for l in err.splitlines():
            m = re.match(r"^FIRMIANA_CTE_STATS: stuck \S+ \d+: (.*)$", l)
            if m:
                reasons[re.sub(r"author/project:\S+", "#", m.group(1))] += 1
        tot0 += t0; tot1 += t1
        if not same:
            bad += 1
        print("%-14s without %6.2fs  with %6.2fs  (+%5.2fs)  C %s  %s" % (name, t0, t1, t1 - t0, "same" if same else "DIFFERS", summ))
    print("total: without %.2fs, with %.2fs, +%.2fs over %d programs; %d failed" % (tot0, tot1, tot1 - tot0, len(progs), bad))
    for r, n in reasons.most_common():
        print("  stuck %4d  %s" % (n, r))
    if not a.work:
        shutil.rmtree(work, ignore_errors=True)
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
