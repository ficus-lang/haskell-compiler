#!/usr/bin/env python3
"""ITER-e (docs/ITER-DESIGN.md section 7.6): List chains with the List rewrite table (Firmiana.Mono.ListFuse) against hand-written C and
against the same build with the table off (FIRMIANA_NO_LISTFUSE=1: the code of elmficITERC1 for these programs).

Modes (one program, the mode is the first argument; `Clock.monotonic` around the work only, the list `data` = List.range 1 m built
before as a top level value):
  range   List.range 1 n |> List.map (\\x -> x * 3) |> List.filter (\\y -> modBy 7 y /= 2) |> List.sum     (no list when fused)
  mapfold List.foldl (+) 0 (List.map (\\x -> x * 3) data)                                               (one list instead of two)
  fold    List.foldl (+) 0 data                                                                         (section 7.1 row (2): no rule)
Hand C: the same loops (a counted loop; a malloc'd linked list of int64 built in order).

  [nice -n 10 taskset -c 2,3] python3 firmiana-tools/list_chain_bench.py --elm BIN --elm-home H --out DIR [--n 100000000] [--m 10000000] [--runs 7]

--rc, gcc -O2 -ffp-contract=off; median of --runs runs; answers must agree. Runs itself once in a 4 GB cgroup. Writes DIR/list_chain_bench.json."""
import argparse, json, os, re, statistics, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
RT = os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(__file__))), "targets", "c")
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}

FMN = """module ListBench exposing (main)

import Cli
import Clock
import Console
import Task exposing (Task)


data : List Int
data =
    List.range 1 %(m)d


work : String -> Int -> Int
work mode n =
    case mode of
        "range" ->
            List.range 1 n |> List.map (\\x -> x * 3) |> List.filter (\\y -> modBy 7 y /= 2) |> List.sum

        "mapfold" ->
            List.foldl (+) 0 (List.map (\\x -> x * 3) data)

        _ ->
            List.foldl (+) 0 data


run : Task String Int
run =
    Cli.arguments
        |> Task.andThen
            (\\args ->
                let
                    mode =
                        Maybe.withDefault "fold" (List.head args)
                in
                Clock.monotonic
                    |> Task.andThen (\\t0 -> let r = work mode %(n)d in Clock.monotonic |> Task.map (\\t1 -> ( r, t1 - t0 )))
            )
        |> Task.andThen (\\( r, ms ) -> Console.printLine (String.fromInt r ++ " " ++ String.fromFloat ms))
        |> Task.map (\\_ -> 0)


main : Cli.Program
main =
    Cli.program identity run
"""

HAND = r"""#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
typedef struct node { int64_t x; struct node *next; } node;
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }
static int64_t mod(int64_t m, int64_t x) { int64_t r = x %% m; return (r != 0 && ((r ^ m) < 0)) ? r + m : r; }
int main(int argc, char **argv) {
  const char *mode = argc > 1 ? argv[1] : "fold";
  node *head = NULL, **tail = &head;
  if (strcmp(mode, "range") != 0)
    for (int64_t i = 1; i <= %(m)dLL; i++) { node *c = malloc(sizeof *c); c->x = i; c->next = NULL; *tail = c; tail = &c->next; }
  volatile int64_t n = %(n)dLL;
  double t0 = now();
  int64_t acc = 0;
  if (strcmp(mode, "range") == 0) { for (int64_t i = 1; i <= n; i++) { int64_t y = i * 3; if (mod(7, y) != 2) acc += y; } }
  else if (strcmp(mode, "mapfold") == 0) { for (node *c = head; c; c = c->next) acc += c->x * 3; }
  else { for (node *c = head; c; c = c->next) acc += c->x; }
  double t1 = now();
  printf("%%lld %%g\n", (long long)acc, t1 - t0);
  return 0;
}
"""

MODES = ["range", "mapfold", "fold"]
BUILDS = [("hand", None), ("fused", {}), ("today", {"FIRMIANA_NO_LISTFUSE": "1"})]


def main():
    if os.environ.get("ITER_BENCH_CAPPED") != "1":
        os.environ["ITER_BENCH_CAPPED"] = "1"
        os.execvp(CAP[0], CAP + [sys.executable, os.path.abspath(__file__)] + sys.argv[1:])
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--out", required=True)
    ap.add_argument("--n", type=int, default=100000000); ap.add_argument("--m", type=int, default=10000000)
    ap.add_argument("--runs", type=int, default=7)
    a = ap.parse_args()
    sizes = {"n": a.n, "m": a.m}
    exes = {}
    for label, extra in BUILDS:
        d = os.path.join(a.out, label)
        os.makedirs(os.path.join(d, "src"), exist_ok=True)
        if extra is None:
            open(os.path.join(d, "hand.c"), "w").write(HAND % sizes)
            b = subprocess.run(["gcc", "-std=c99", "-D_POSIX_C_SOURCE=199309L", "-O2", "-ffp-contract=off", "hand.c", "-o", "x"], cwd=d, capture_output=True, text=True)
        else:
            json.dump(ELM_JSON, open(os.path.join(d, "elm.json"), "w"), indent=4)
            open(os.path.join(d, "src", "ListBench.fmn"), "w").write(FMN % sizes)
            env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home), FIRMIANA_LISTFUSE_STATS="1", **extra)
            p = subprocess.run([os.path.abspath(a.elm), "make", "src/ListBench.fmn", "--output=x.c", "--rc"], cwd=d, env=env, capture_output=True, text=True)
            if p.returncode: print("FAIL", label, (p.stdout + p.stderr)[-800:]); return 1
            m = re.search(r"FIRMIANA_LISTFUSE_STATS: (\d+)", p.stderr)
            print("%s: %s chains rewritten" % (label, m.group(1) if m else "?"))
            b = subprocess.run(["gcc", "-std=c99", "-O2", "-ffp-contract=off", "-w", "-I", RT, "x.c", "-o", "x", "-lm"], cwd=d, capture_output=True, text=True)
        if b.returncode: print("FAIL gcc", label, b.stderr[-800:]); return 1
        exes[label] = os.path.join(d, "x")
    res = {"n": a.n, "m": a.m}
    ok = True
    for mode in MODES:
        elems = a.n if mode == "range" else a.m
        answers = {}
        for label, _ in BUILDS:
            times = []
            for _ in range(a.runs):
                p = subprocess.run([exes[label], mode], capture_output=True, text=True)
                if p.returncode: print("FAIL run", label, mode, p.returncode, p.stderr[-300:]); return 1
                r, ms = p.stdout.split()
                answers[label] = r; times.append(float(ms))
            med = statistics.median(times)
            res.setdefault(mode, {})[label] = {"ms": med, "min": min(times), "max": max(times), "ns_per_elem": med * 1e6 / elems}
            print("%-8s %-6s median %9.2f ms (%.2f .. %.2f)  %.3f ns/elem" % (mode, label, med, min(times), max(times), med * 1e6 / elems), flush=True)
        same = len(set(answers.values())) == 1
        ok = ok and same
        r = res[mode]
        print("%-8s answers agree: %s; fused / hand = %.2f, today / hand = %.2f, today / fused = %.2f"
              % (mode, "yes" if same else "NO", r["fused"]["ms"] / r["hand"]["ms"], r["today"]["ms"] / r["hand"]["ms"], r["today"]["ms"] / r["fused"]["ms"]))
    json.dump(res, open(os.path.join(a.out, "list_chain_bench.json"), "w"), indent=1)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
