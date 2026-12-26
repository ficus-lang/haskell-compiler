#!/usr/bin/env python3
"""W4 (docs/WASM-DESIGN.md section 5): the runall programs built several ways from the same generated C, checked and timed.

For every distinct .fmn of firmiana-tests/runall/suite.json: `fmn make --target=wasm` (the "base" build, section 6 flags),
then from its C:
  wasm builds (wasi-sdk clang unless noted), run under wasmtime:
    base        as fmn makes it
    clang17     the clang on PATH (17) targeting wasm32-wasip1 with the wasi-sdk sysroot, resource dir and wasm-ld
    nojt        -fno-jump-tables (switches become compare chains, not br_table)
    mv          -mmultivalue -Xclang -target-abi -Xclang experimental-mv (structs and unions passed as scalars)
  engines on the base build: wasmer (`wasmer run`)
  native: clang (17), clang-23 (the LLVM major of wasi-sdk 34, which has no x86 backend), gcc; -O2 -ffp-contract=off
Every run of every test of that source is compared with its golden file (as runall/wasm.py does); times are the best
of --repeat whole-process runs, each run in a systemd-run --user scope with MemoryMax=4G. Prints one row per program
(ms) and the medians of time/base per column over the compute group (native gcc 20 ms or more).

  variants.py --elm COMPILER [--only a,b] [--repeat 5] [--cols base,nojt,...] [--json OUT]
  env: WASI_SDK_PATH (required), CLAUDE_CODE_TMPDIR (work directory)
"""
import argparse, json, os, shutil, statistics, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "..", "firmiana-tests", "runall"))
import wasm  # noqa: E402

SDK = os.environ.get("WASI_SDK_PATH", "/opt/wasi-sdk")
WCLANG = os.path.join(SDK, "bin", "clang")
SYSROOT = os.path.join(SDK, "share", "wasi-sysroot")
WFLAGS = ["--target=wasm32-wasip1", "--sysroot=" + SYSROOT, "-std=c99", "-O2", "-ffp-contract=off", "-DFMN_NO_BIG_STACK"]
LFLAGS = ["-Wl,--stack-first", "-Wl,-z,stack-size=8388608", "-Wl,--max-memory=4294967296"]
NFLAGS = ["-std=c99", "-O2", "-ffp-contract=off"]
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G"]


def resource_dir():
    return subprocess.run([WCLANG, "-print-resource-dir"], capture_output=True, text=True).stdout.strip()


WASM_VARIANTS = {
    "clang17": lambda: ["clang"] + WFLAGS + ["-resource-dir=" + resource_dir(), "-fuse-ld=" + os.path.join(SDK, "bin", "wasm-ld")],
    "nojt": lambda: [WCLANG] + WFLAGS + ["-fno-jump-tables"],
    "mv": lambda: [WCLANG] + WFLAGS + ["-mmultivalue", "-Xclang", "-target-abi", "-Xclang", "experimental-mv"],
}
NATIVE = {"clang": "clang", "clang23": "clang-23", "gcc": "gcc"}
ALL = ["base", "clang17", "nojt", "mv", "wasmer", "clang", "clang23", "gcc"]


def build(col, cfile, out):
    if col in WASM_VARIANTS:
        cmd = WASM_VARIANTS[col]() + LFLAGS + [cfile, "-o", out, "-lm"]
    else:
        cmd = [NATIVE[col]] + NFLAGS + [cfile, "-o", out, "-lm", "-lpthread"]
    p = subprocess.run(cmd, capture_output=True, text=True)
    return p.returncode == 0, p.stderr[-300:]


def run_cmd(col, exe):
    if col == "wasmer": return [os.environ.get("WASMER", "wasmer"), "run", exe]
    if col in NATIVE: return [exe]
    return wasm.wasmtime_cmd(exe)


def best_ms(cmd, repeat):
    best = None
    for _ in range(repeat):
        t0 = time.perf_counter()
        p = subprocess.run(CAP + cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=900)
        ms = (time.perf_counter() - t0) * 1000
        if p.returncode != 0: return None
        best = ms if best is None else min(best, ms)
    return best


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--elm", required=True)
    ap.add_argument("--only")
    ap.add_argument("--repeat", type=int, default=5)
    ap.add_argument("--cols", default=",".join(ALL))
    ap.add_argument("--json")
    a = ap.parse_args()
    cols = a.cols.split(",")
    compiler = os.path.abspath(a.elm)
    work = tempfile.mkdtemp(prefix="wasmprof.", dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    tests = wasm.tests_with_fmn(a.only)
    res, bad = {}, 0
    print("%-14s" % "program" + "".join("%9s" % c for c in cols), flush=True)
    try:
        for src in dict.fromkeys(os.path.normpath(os.path.join(wasm.HERE, t["fmn"])) for t in tests):
            name = os.path.splitext(os.path.basename(src))[0]
            base = os.path.join(work, name.lower() + ".wasm")
            ok, msg, cfile = wasm.build_wasm(compiler, src, base)
            if not ok:
                print("%-14s base not built: %s" % (name, msg.strip()[-200:])); bad += 1; continue
            row = {}
            for col in cols:
                exe = base if col in ("base", "wasmer") else os.path.join(work, "%s_%s%s" % (name.lower(), col, ".wasm" if col in WASM_VARIANTS else ""))
                if exe != base:
                    ok, msg = build(col, cfile, exe)
                    if not ok:
                        print("  %s %s: not built: %s" % (name, col, msg.strip().splitlines()[-1:])); row[col] = None; continue
                for t in tests:
                    if os.path.normpath(os.path.join(wasm.HERE, t["fmn"])) != src: continue
                    st, detail = wasm.check(t, run_cmd(col, exe), wasm.golden(t))
                    if st != "SAME":
                        bad += 1; print("  DIFF %s %s: %s %s" % (t["name"], col, st, detail[:200]))
                row[col] = best_ms(run_cmd(col, exe), a.repeat)
            res[name] = row
            print("%-14s" % name + "".join("%9s" % ("%.0f" % row[c] if row.get(c) else "-") for c in cols), flush=True)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    compute = [r for r in res.values() if (r.get("gcc") or 99) >= 20 and r.get("base")]
    print("median of col/base over the compute group (%d programs): " % len(compute) +
          " ".join("%s=%.2f" % (c, statistics.median(v)) for c in cols
                   for v in [[r[c] / r["base"] for r in compute if r.get(c)]] if v))
    print("variants: %d programs, %d differences from golden" % (len(res), bad))
    if a.json: json.dump(res, open(a.json, "w"), indent=1)
    return 0


if __name__ == "__main__":
    sys.exit(main())
