#!/usr/bin/env python3
"""WASM spike timing (docs/WASM-SPIKE.md): wall time, best of N, of each program built by build.sh.
usage: firmiana-tools/safe python3 firmiana-tools/wasm/bench.py WORKDIR [--runs 5]
Modes: native (gcc -O2), wasmtime (JIT, includes module compile), node (WASI loader, includes compile),
js (the JS backend's output run by targets' runner.js). Whole process time, so startup is included."""
import argparse, os, subprocess, time

HERE = os.path.dirname(os.path.abspath(__file__))
PROGS = ["sieve", "nbody", "bintree"]

def cmd(w, p, mode):
    out = os.path.join(w, "out")
    return {
        "native": ([os.path.join(out, p + ".native")], out),
        "wasmtime": (["wasmtime", "run", p + ".wasm"], out),
        "node": (["node", "--no-warnings", os.path.join(HERE, "run_wasi.mjs"), p + ".wasm"], out),
        "js": (["node", "runner.js"], os.path.join(w, "src", p)),
        "wasmtime-opt": (["wasmtime", "run", p + ".opt.wasm"], out),
        "node-opt": (["node", "--no-warnings", os.path.join(HERE, "run_wasi.mjs"), p + ".opt.wasm"], out),
        "empty-node": (["node", "-e", "0"], out),
        "empty-wasmtime": (["wasmtime", "--version"], out),
    }[mode]

def best(argv, cwd, runs):
    ts = []
    for _ in range(runs):
        t = time.perf_counter()
        subprocess.run(argv, cwd=cwd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
        ts.append(time.perf_counter() - t)
    return min(ts)

def main():
    ap = argparse.ArgumentParser(); ap.add_argument("workdir"); ap.add_argument("--runs", type=int, default=5)
    ap.add_argument("--opt", action="store_true", help="also time the wasm-opt -O3 builds (build.sh with WASM_OPT set)")
    a = ap.parse_args()
    modes = ["native", "wasmtime", "node", "js"] + (["wasmtime-opt", "node-opt"] if a.opt else [])
    print("| program | " + " | ".join(m + " ms" for m in modes) + " |")
    print("|---" * (len(modes) + 1) + "|")
    for p in PROGS:
        ts = [best(*cmd(a.workdir, p, m), a.runs) * 1000 for m in modes]
        print(f"| {p} | " + " | ".join(f"{t:.0f}" for t in ts) + " |", flush=True)
    print("startup only: node -e 0 = %.0f ms" % (best(*cmd(a.workdir, "", "empty-node"), a.runs) * 1000))

if __name__ == "__main__":
    main()
