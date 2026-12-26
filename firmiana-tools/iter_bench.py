#!/usr/bin/env python3
"""ITER (docs/ITER-DESIGN.md section 7): the hamnthstream variants: (a) the direct loop (targets/hamnth), (b) the CIS stream,
(c) the CIS stream with list queues, (d) Iter.unfold + Iter.nth (targets/hamnthstream/src/HamNthIter.fmn).

  [nice -n 10 taskset -c 2,3] python3 firmiana-tools/iter_bench.py --elm BIN --elm-home H --out DIR [--sizes 1000000,100000000] [--runs 5]

--rc, gcc -O2 -ffp-contract=off; median wall time of --runs runs, the maximum resident set size of one more; one run at a time;
the printed answers must be equal. The script runs itself once in a 4 GB cgroup, so that a timed run starts the program alone
(starting a scope per run costs tens of ms); niceness and CPU affinity of the caller are kept. Writes DIR/iter_bench.json."""
import argparse, json, os, re, shutil, statistics, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
RT = os.path.join(os.path.dirname(REPO), "targets", "c")
T = os.path.join(REPO, "targets")
VARIANTS = [("a direct", "hamnth", "HamNth"), ("b CIS", "hamnthstream", "HamNthStream"),
            ("c list", "hamnthstream", "HamNthStreamList"), ("d Iter", "hamnthstream", "HamNthIter")]
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]


def main():
    if os.environ.get("ITER_BENCH_CAPPED") != "1":
        os.environ["ITER_BENCH_CAPPED"] = "1"
        os.execvp(CAP[0], CAP + [sys.executable, os.path.abspath(__file__)] + sys.argv[1:])
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--out", required=True)
    ap.add_argument("--sizes", default="1000000,100000000"); ap.add_argument("--runs", type=int, default=5)
    a = ap.parse_args()
    res = {}
    for n in [int(x) for x in a.sizes.split(",")]:
        answers = {}
        for label, project, module in VARIANTS:
            d = os.path.join(a.out, "n%d" % n, module)
            os.makedirs(os.path.join(d, "src"), exist_ok=True)
            shutil.copy(os.path.join(T, project, "elm.json"), d)
            text = open(os.path.join(T, project, "src", module + ".fmn")).read()
            assert "\n    1000000\n" in text
            open(os.path.join(d, "src", module + ".fmn"), "w").write(text.replace("\n    1000000\n", "\n    %d\n" % n, 1))
            env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home))
            p = subprocess.run([os.path.abspath(a.elm), "make", "src/%s.fmn" % module, "--output=x.c", "--rc"], cwd=d, env=env, capture_output=True, text=True)
            if p.returncode: print("FAIL", label, (p.stdout + p.stderr)[-800:]); return 1
            b = subprocess.run(["gcc", "-std=c99", "-O2", "-ffp-contract=off", "-w", "-I", RT, "x.c", "-o", "x", "-lm"], cwd=d, capture_output=True, text=True)
            if b.returncode: print("FAIL gcc", label, b.stderr[-800:]); return 1
            exe, times = os.path.join(d, "x"), []
            for _ in range(a.runs):
                t0 = time.perf_counter()
                p = subprocess.run([exe], capture_output=True, text=True)
                times.append((time.perf_counter() - t0) * 1000)
                if p.returncode: print("FAIL run", label, p.returncode, p.stderr[-300:]); return 1
            answers[label] = re.sub(r": \(\)", "", p.stdout + p.stderr)
            m = subprocess.run(["/usr/bin/time", "-f", "RSS %M", exe], capture_output=True, text=True)
            rss = int(re.search(r"RSS (\d+)", m.stderr).group(1)) / 1024.0
            res.setdefault(str(n), {})[label] = {"ms": statistics.median(times), "min": min(times), "max": max(times), "rss_mb": rss}
            print("n=%d %-9s median %9.1f ms (%.1f .. %.1f)  rss %7.1f MB" % (n, label, statistics.median(times), min(times), max(times), rss), flush=True)
        same = len(set(answers.values())) == 1
        print("n=%d answers agree: %s" % (n, "yes" if same else "NO"))
        json.dump(res, open(os.path.join(a.out, "iter_bench.json"), "w"), indent=1)
        if not same: return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
