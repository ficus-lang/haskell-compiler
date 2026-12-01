#!/usr/bin/env python3
"""W0 (docs/WASM-DESIGN.md section 7): the WASM benchmark step. Report only: it never fails (the machine may be loaded).

For every distinct .fic source of suite.json: the C that `ficus make --target=wasm` generates is also built natively with
clang and gcc (-std=c99 -O2 -ffp-contract=off); each build is timed as a whole process, best of --repeat runs: native gcc,
native clang, wasmtime, node (node:wasi), wasmer when installed (W4, report only: never compared with the baseline).
Ratios per program: wasmtime/clang, wasmtime/gcc, node/wasmtime, wasmer/wasmtime, and the median of
each over the compute group (native gcc 20 ms or more), the startup group (under 20 ms) and all. The first run writes the baseline JSON; later runs compare with it and print a WORSE line for every
ratio that grew by more than --tolerance (default 15%). The latest results are written beside the baseline.

  bench.py --elm COMPILER [--baseline FILE] [--repeat 3] [--only a,b] [--save-baseline]
  env: WASI_SDK_PATH (required; without it the step prints SKIP), ELM_HOME, WASMTIME, NODE
"""
import argparse, datetime, json, os, shutil, statistics, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import wasm  # noqa: E402
import wasmer_leg  # noqa: E402  (W4: wasmer, report only)

STARTUP_MS = 20
RATIOS = [("wasmtime/clang", "wasmtime", "clang"), ("wasmtime/gcc", "wasmtime", "gcc"), ("node/wasmtime", "node", "wasmtime")]


def best_ms(cmd, repeat):
    best = None
    for _ in range(repeat):
        t0 = time.perf_counter()
        p = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=900)
        ms = (time.perf_counter() - t0) * 1000
        if p.returncode != 0: return None
        best = ms if best is None else min(best, ms)
    return best


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--elm", required=True)
    ap.add_argument("--baseline", default=os.path.join(HERE, "results", "wasm-bench-baseline.json"))
    ap.add_argument("--save-baseline", action="store_true", help="replace the baseline with this run")
    ap.add_argument("--repeat", type=int, default=3)
    ap.add_argument("--only")
    ap.add_argument("--tolerance", type=float, default=0.15)
    a = ap.parse_args()
    if not os.environ.get("WASI_SDK_PATH"):
        print("wasm-bench: SKIP (WASI_SDK_PATH is not set)"); return 0
    compiler = os.path.abspath(a.elm)
    work = tempfile.mkdtemp(prefix="wasmbench.", dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    res = {"when": datetime.datetime.now().isoformat(timespec="seconds"), "repeat": a.repeat, "programs": {}}
    try:
        seen = set()
        for t in wasm.tests_with_fic(a.only):
            src = os.path.normpath(os.path.join(HERE, t["fic"]))
            if src in seen: continue
            seen.add(src)
            name = os.path.splitext(os.path.basename(src))[0]
            out = os.path.join(work, name.lower() + ".wasm")
            ok, msg, cfile = wasm.build_wasm(compiler, src, out)
            if not ok:
                print("%-14s not built: %s" % (name, msg.strip().splitlines()[-1:] or ["?"])); continue
            exes = {}
            for cc in ("gcc", "clang"):
                exe = os.path.join(work, "%s_%s" % (name.lower(), cc))
                if shutil.which(cc) and subprocess.run([cc, "-std=c99", "-O2", "-ffp-contract=off", cfile, "-o", exe, "-lm", "-lpthread"],
                                                       capture_output=True).returncode == 0:
                    exes[cc] = [exe]
            exes["wasmtime"] = wasm.wasmtime_cmd(out)
            exes["node"] = wasm.node_cmd(out)
            if wasmer_leg.cmd(out): exes["wasmer"] = wasmer_leg.cmd(out)
            ms = {k: best_ms(cmd, a.repeat) for k, cmd in exes.items()}
            ratios = {r: (ms[x] / ms[y]) if ms.get(x) and ms.get(y) else None for r, x, y in RATIOS + [wasmer_leg.RATIO]}
            res["programs"][name] = {"ms": ms, "ratios": ratios}
            print("%-14s %s   %s" % (name, " ".join("%s=%.0f" % (k, v) for k, v in ms.items() if v is not None),
                                     " ".join("%s=%.2f" % (r, v) for r, v in ratios.items() if v is not None)), flush=True)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    # groups: "startup" = native gcc under STARTUP_MS (the time is mostly engine start and module compilation), "compute" = the rest
    def group(p): return "startup" if (p["ms"].get("gcc") or 0) < STARTUP_MS else "compute"
    res["median"] = {}
    for g in ("compute", "startup", "all"):
        ps = [p for p in res["programs"].values() if g == "all" or group(p) == g]
        med = {}
        for r, _, _ in RATIOS + [wasmer_leg.RATIO]:
            vs = [p["ratios"][r] for p in ps if p["ratios"].get(r)]
            med[r] = statistics.median(vs) if vs else None
        res["median"][g] = med
        print("median %s (%d): " % (g, len(ps)) + " ".join("%s=%.2f" % (r, v) for r, v in med.items() if v is not None))
    worse = 0
    base = None
    if os.path.exists(a.baseline) and not a.save_baseline:
        base = json.load(open(a.baseline))
        for name, p in res["programs"].items():
            for r, v in p["ratios"].items():
                if r == wasmer_leg.RATIO[0]: continue   # report only (W4)
                b = base.get("programs", {}).get(name, {}).get("ratios", {}).get(r)
                if v and b and v > b * (1 + a.tolerance):
                    worse += 1
                    print("WORSE %s %s: %.2f, baseline %.2f (+%.0f%%)" % (name, r, v, b, (v / b - 1) * 100))
    os.makedirs(os.path.dirname(os.path.abspath(a.baseline)), exist_ok=True)
    if base is None:
        json.dump(res, open(a.baseline, "w"), indent=1)
        note = "baseline written to " + os.path.basename(a.baseline)
    else:
        json.dump(res, open(os.path.join(os.path.dirname(os.path.abspath(a.baseline)), "wasm-bench-latest.json"), "w"), indent=1)
        note = "%d ratios worse than the baseline by more than %.0f%% (report only)" % (worse, a.tolerance * 100)
    print("wasm-bench: %d programs; %s" % (len(res["programs"]), note))
    return 0


if __name__ == "__main__":
    sys.exit(main())
