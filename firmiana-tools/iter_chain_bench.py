#!/usr/bin/env python3
"""ITER-b (docs/ITER-DESIGN.md section 7, benchmarks): the chain `Iter.range 1 n |> Iter.map f |> Iter.filter p |> Iter.sum` against the
same loop written by hand (a tail-recursive function). Gate: the chain <= 1.2 x the loop at 10^8.

  [nice -n 10 taskset -c 2,3] python3 firmiana-tools/iter_chain_bench.py --elm BIN --elm-home H --out DIR [--sizes 100000000] [--runs 7]

--rc, gcc -O2 -ffp-contract=off; median wall time of --runs runs, the maximum resident set size of one more; the printed answers must
be equal. Runs itself once in a 4 GB cgroup (as iter_bench.py). With FIRMIANA_NO_ITERFUSE=1 in the environment the chain is not fused (for
comparison). Writes DIR/iter_chain_bench.json."""
import argparse, json, os, re, statistics, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
RT = os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(__file__))), "targets", "c")
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]

ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}

MAIN = """
main : Program () () ()
main =
    Platform.worker
        { init = \\_ -> let _ = Debug.log "sum" (total target) in ( (), Cmd.none )
        , update = \\_ _ -> ( (), Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""

LOOP = """module ChainLoop exposing (main)


target : Int
target =
    %d


loop : Int -> Int -> Int -> Int
loop i n acc =
    if i > n then
        acc

    else
        let
            y =
                i * 3
        in
        if modBy 7 y /= 2 then
            loop (i + 1) n (acc + y)

        else
            loop (i + 1) n acc


total : Int -> Int
total n =
    loop 1 n 0
""" + MAIN

CHAIN = """module ChainIter exposing (main)

import Iter


target : Int
target =
    %d


total : Int -> Int
total n =
    Iter.range 1 n |> Iter.map (\\x -> x * 3) |> Iter.filter (\\y -> modBy 7 y /= 2) |> Iter.sum
""" + MAIN

VARIANTS = [("loop", "ChainLoop", LOOP), ("chain", "ChainIter", CHAIN)]


def main():
    if os.environ.get("ITER_BENCH_CAPPED") != "1":
        os.environ["ITER_BENCH_CAPPED"] = "1"
        os.execvp(CAP[0], CAP + [sys.executable, os.path.abspath(__file__)] + sys.argv[1:])
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--out", required=True)
    ap.add_argument("--sizes", default="100000000"); ap.add_argument("--runs", type=int, default=7)
    a = ap.parse_args()
    res = {}
    for n in [int(x) for x in a.sizes.split(",")]:
        answers = {}
        for label, module, text in VARIANTS:
            d = os.path.join(a.out, "n%d" % n, module)
            os.makedirs(os.path.join(d, "src"), exist_ok=True)
            json.dump(ELM_JSON, open(os.path.join(d, "elm.json"), "w"), indent=4)
            open(os.path.join(d, "src", module + ".fmn"), "w").write(text % n)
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
            answers[label] = p.stdout + p.stderr
            m = subprocess.run(["/usr/bin/time", "-f", "RSS %M", exe], capture_output=True, text=True)
            rss = int(re.search(r"RSS (\d+)", m.stderr).group(1)) / 1024.0
            res.setdefault(str(n), {})[label] = {"ms": statistics.median(times), "min": min(times), "max": max(times), "rss_mb": rss}
            print("n=%d %-6s median %9.1f ms (%.1f .. %.1f)  rss %7.1f MB" % (n, label, statistics.median(times), min(times), max(times), rss), flush=True)
        same = len(set(answers.values())) == 1
        r = res[str(n)]["chain"]["ms"] / res[str(n)]["loop"]["ms"]
        print("n=%d answers agree: %s; chain / loop = %.2f (gate <= 1.2: %s)" % (n, "yes" if same else "NO", r, "ok" if r <= 1.2 else "FAIL"))
        json.dump(res, open(os.path.join(a.out, "iter_chain_bench.json"), "w"), indent=1)
        if not same: return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
