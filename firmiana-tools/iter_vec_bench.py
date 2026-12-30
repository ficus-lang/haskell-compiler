#!/usr/bin/env python3
"""ITER-c (docs/ITER-DESIGN.md section 7, benchmarks): Vector loops written with Iter against their hand-written forms, at n elements,
each operation run `rounds` (10) times on a vector of `Vector.initialize n`:

  map     `Iter.fromVector v |> Iter.map f |> Iter.toVector` against `Vector.map f v`          gate <= 1.2 x
  update  `Iter.foldl (\\i w -> Vector.set i (g i) w) v (Iter.until 0 n)` against the same loop by hand (HOIST applied)
          gate <= 1.2 x, and the number of vector copies (vec_copy of FMN_STATS) equal

  [nice -n 10 taskset -c 2,3] python3 firmiana-tools/iter_vec_bench.py --elm BIN --elm-home H --out DIR [--sizes 10000000] [--runs 7]

--rc, gcc -O2 -ffp-contract=off; median wall time of --runs runs, the maximum resident set size of one more; the printed answers of each
pair must be equal; vec_copy from one more build with -DFMN_STATS. Runs itself once in a 4 GB cgroup (as iter_bench.py).
Writes DIR/iter_vec_bench.json."""
import argparse, json, os, re, statistics, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
RT = os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(__file__))), "targets", "c")
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]

ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}

HEAD = """module %(module)s exposing (main)

import Iter
import Vector exposing (Vector)


target : Int
target =
    %(n)d


rounds : Int -> Vector Int -> Vector Int
rounds k v =
    if k <= 0 then
        v

    else
        rounds (k - 1) (op v)


main : Program () () ()
main =
    Platform.worker
        { init = \\_ -> let _ = Debug.log "sum" (Vector.foldl (+) 0 (rounds 10 (Vector.initialize target (\\i -> i * 7 + 1)))) in ( (), Cmd.none )
        , update = \\_ _ -> ( (), Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }

"""

OPS = {
    "VecMapHand": "op : Vector Int -> Vector Int\nop v =\n    Vector.map (\\x -> modBy 1000003 (x * 3 + 1)) v\n",
    "VecMapIter": "op : Vector Int -> Vector Int\nop v =\n    Iter.fromVector v |> Iter.map (\\x -> modBy 1000003 (x * 3 + 1)) |> Iter.toVector\n",
    "VecUpdHand": ("op : Vector Int -> Vector Int\nop v =\n    go 0 (Vector.length v) v\n\n\n"
                   "go : Int -> Int -> Vector Int -> Vector Int\ngo i n w =\n    if i >= n then\n        w\n\n    else\n"
                   "        go (i + 1) n (Vector.set i (modBy 1000003 (i * 5 + 3)) w)\n"),
    "VecUpdIter": ("op : Vector Int -> Vector Int\nop v =\n"
                   "    Iter.foldl (\\i w -> Vector.set i (modBy 1000003 (i * 5 + 3)) w) v (Iter.until 0 (Vector.length v))\n"),
}
PAIRS = [("map", "VecMapHand", "VecMapIter"), ("update", "VecUpdHand", "VecUpdIter")]


def build(a, d, module, n, extra):
    os.makedirs(os.path.join(d, "src"), exist_ok=True)
    json.dump(ELM_JSON, open(os.path.join(d, "elm.json"), "w"), indent=4)
    open(os.path.join(d, "src", module + ".fmn"), "w").write(HEAD % {"module": module, "n": n} + OPS[module])
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home))
    p = subprocess.run([os.path.abspath(a.elm), "make", "src/%s.fmn" % module, "--output=x.c", "--rc"], cwd=d, env=env, capture_output=True, text=True)
    if p.returncode: print("FAIL", module, (p.stdout + p.stderr)[-800:]); return None
    out = os.path.join(d, "x" + ("_stats" if extra else ""))
    b = subprocess.run(["gcc", "-std=c99", "-O2", "-ffp-contract=off", "-w", *extra, "-I", RT, "x.c", "-o", out, "-lm"], cwd=d, capture_output=True, text=True)
    if b.returncode: print("FAIL gcc", module, b.stderr[-800:]); return None
    return out


def main():
    if os.environ.get("ITER_BENCH_CAPPED") != "1":
        os.environ["ITER_BENCH_CAPPED"] = "1"
        os.execvp(CAP[0], CAP + [sys.executable, os.path.abspath(__file__)] + sys.argv[1:])
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--out", required=True)
    ap.add_argument("--sizes", default="10000000"); ap.add_argument("--runs", type=int, default=7)
    a = ap.parse_args()
    res, bad = {}, 0
    for n in [int(x) for x in a.sizes.split(",")]:
        for label, hand, it in PAIRS:
            got = {}
            for module in (hand, it):
                d = os.path.join(a.out, "n%d" % n, module)
                exe = build(a, d, module, n, [])
                stats_exe = build(a, d, module, n, ["-DFMN_STATS"])
                if exe is None or stats_exe is None: return 1
                times = []
                for _ in range(a.runs):
                    t0 = time.perf_counter()
                    p = subprocess.run([exe], capture_output=True, text=True)
                    times.append((time.perf_counter() - t0) * 1000)
                    if p.returncode: print("FAIL run", module, p.returncode, p.stderr[-300:]); return 1
                m = subprocess.run(["/usr/bin/time", "-f", "RSS %M", exe], capture_output=True, text=True)
                rss = int(re.search(r"RSS (\d+)", m.stderr).group(1)) / 1024.0
                s = subprocess.run([stats_exe], capture_output=True, text=True)
                copies = (re.findall(r"vec_copy (\d+)", s.stderr) or ["?"])[-1]
                got[module] = (p.stdout + p.stderr, statistics.median(times), copies)
                res.setdefault(str(n), {})[module] = {"ms": statistics.median(times), "min": min(times), "max": max(times), "rss_mb": rss,
                                                      "vec_copy": copies}
                print("n=%d %-11s median %9.1f ms (%.1f .. %.1f)  rss %7.1f MB  vec_copy %s" % (n, module, statistics.median(times), min(times), max(times), rss, copies), flush=True)
            r = got[it][1] / got[hand][1]
            same = got[it][0] == got[hand][0]
            copies_ok = label != "update" or got[it][2] == got[hand][2]
            ok = same and copies_ok and r <= 1.2
            bad += 0 if ok else 1
            print("n=%d %s: Iter / hand = %.2f, answers %s%s (gate <= 1.2: %s)" % (n, label, r, "agree" if same else "DIFFER",
                  ", vec_copy %s" % ("equal" if copies_ok else "DIFFER") if label == "update" else "", "ok" if ok else "FAIL"))
        json.dump(res, open(os.path.join(a.out, "iter_vec_bench.json"), "w"), indent=1)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
