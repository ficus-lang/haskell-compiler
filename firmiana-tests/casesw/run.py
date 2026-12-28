#!/usr/bin/env python3
"""CASE-sw correctness: the case benchmarks (gen.py, N = 4 8 16 60 200, random and runs order, few repetitions) and
Edge.elm against Elm's output (expected/*.out, made by --regen with Elm 0.19.3 and node).

Each program: Firmiana --rc to C; the C must hold a `switch (` from CaseSwitch (and none with FIRMIANA_NO_CASESW=1); gcc and
clang at -O2 -Wall -Wextra -pedantic (no diagnostics), gcc with ASan/UBSan, and the chain build (FIRMIANA_NO_CASESW=1),
each run and compared with Elm; with --wasm also wasi-sdk clang (-O2, and -fno-jump-tables) run on wasmtime.

usage: run.py --elm BIN --safe SAFE --elm-home DIR [--wasm] [--regen --elm-ref ELM0193] [--only a,b]
"""
import argparse, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
RT = os.path.abspath(os.path.join(REPO, "..", "targets", "c"))
sys.path.insert(0, HERE)
import gen

CASES = [("Edge", None, None)] + [("case%d%s" % (n, o), n, o) for n in (4, 8, 16, 60, 200) for o in ("", "runs")]
WARN = ["-std=c99", "-pedantic", "-Wall", "-Wextra", "-Wno-unused-function", "-ffp-contract=off", "-O2"]
SAN = ["-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g", "-DFMN_NO_POOL", "-Wno-maybe-uninitialized"]
WASI = os.environ.get("WASI_SDK_PATH") or "/opt/wasi-sdk"
WASM = ["--target=wasm32-wasip1", "--sysroot=" + WASI + "/share/wasi-sysroot", "-std=c99", "-ffp-contract=off", "-O2",
        "-DFMN_NO_BIG_STACK", "-w", "-Wl,--stack-first", "-Wl,-z,stack-size=8388608", "-Wl,--max-memory=4294967296"]
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]     # each test program at most 4 GB (a cgroup: ASan and wasmtime reserve far more address space than ulimit -v allows)


def project(d, name, n, order, ext):
    os.makedirs(os.path.join(d, "src"), exist_ok=True)
    with open(os.path.join(d, "elm.json"), "w") as f:
        import json; json.dump(gen.ELM_JSON, f, indent=4)
    if n is None:
        shutil.copy(os.path.join(HERE, "Edge.elm"), os.path.join(d, "src", "Edge." + ext)); return "Edge." + ext
    with open(os.path.join(d, "src", "Case%d.%s" % (n, ext)), "w") as f: f.write(gen.gen(n, 3, order == "runs"))
    return "Case%d.%s" % (n, ext)


def run(cmd, **kw):
    return subprocess.run(CAP + cmd, capture_output=True, text=True, **kw)


def native_env():
    path = ":".join(p for p in os.environ.get("PATH", "").split(":") if "wasi-sdk" not in p)     # W1: wasi clang first on PATH
    return dict(os.environ, PATH=path)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--safe", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--wasm", action="store_true"); ap.add_argument("--regen", action="store_true"); ap.add_argument("--elm-ref")
    ap.add_argument("--only")
    a = ap.parse_args()
    only = set(a.only.split(",")) if a.only else None
    env = dict(native_env(), ELM_HOME=os.path.abspath(a.elm_home))
    os.makedirs(os.path.join(HERE, "expected"), exist_ok=True)
    tmp = tempfile.mkdtemp(prefix="casesw-", dir=os.environ.get("CLAUDE_CODE_TMPDIR") or os.environ.get("TMPDIR"))
    bad = ok = 0
    for name, n, order in CASES:
        if only and name not in only: continue
        exp_path = os.path.join(HERE, "expected", name + ".out")
        if a.regen:
            d = os.path.join(tmp, "elm-" + name); src = project(d, name, n, order, "elm")
            p = subprocess.run([a.elm_ref, "make", "src/" + src, "--output=x.js"], cwd=d, env=env, capture_output=True, text=True)
            if p.returncode: print("FAIL %s: elm %s" % (name, p.stdout[-300:])); bad += 1; continue
            r = subprocess.run(["node", "-e", "require('./x.js').Elm.%s.init()" % src.split(".")[0]], cwd=d, capture_output=True, text=True)
            open(exp_path, "w").write("".join(l for l in (r.stdout + r.stderr).splitlines(True) if not l.startswith("Compiled in DEV mode"))); print("regen %s" % name)
        want = open(exp_path).read()
        d = os.path.join(tmp, name); src = project(d, name, n, order, "fmn")
        builds = []
        for mode, extra_env in (("switch", {}), ("chain", {"FIRMIANA_NO_CASESW": "1"})):
            p = subprocess.run([a.safe, a.elm, "make", "src/" + src, "--output=%s.c" % mode, "--rc"], cwd=d, env=dict(env, **extra_env), capture_output=True, text=True)
            if p.returncode: print("FAIL %s %s: compiler %s" % (name, mode, (p.stdout + p.stderr)[-400:])); bad += 1; continue
            text = open(os.path.join(d, mode + ".c")).read()
            has = "switch (((fmn_hdr *)(s" in text or any(l.lstrip().startswith("switch (s") for l in text.split("\n"))
            if has != (mode == "switch"): print("FAIL %s %s: switch from CaseSwitch %s" % (name, mode, "missing" if mode == "switch" else "present")); bad += 1
            if ("#pragma GCC optimize" in text) != (mode == "switch"): print("FAIL %s %s: the GCC no-jump-tables pragma is %s" % (name, mode, "missing" if mode == "switch" else "present")); bad += 1
            builds.append(mode)
        legs = [("switch", "gcc", WARN), ("switch", "clang", WARN), ("switch", "gcc", WARN + SAN), ("chain", "gcc", WARN)]
        for mode, cc, flags in legs:
            if mode not in builds: continue
            exe = os.path.join(d, "%s_%s_%d" % (mode, cc, len(flags)))
            b = subprocess.run([cc, *flags, "-I", RT, os.path.join(d, mode + ".c"), "-o", exe, "-lm"], capture_output=True, text=True, env=env)
            if b.returncode or b.stderr: print("FAIL %s %s %s: %s" % (name, mode, cc, b.stderr[-400:])); bad += 1; continue
            r = run([exe])
            tag = "%s %s %s%s" % (name, mode, cc, " san" if len(flags) > len(WARN) else "")
            if r.stdout + r.stderr == want: print("ok   " + tag); ok += 1
            else: print("DIFF " + tag + ": " + (r.stdout + r.stderr)[:200]); bad += 1
        if a.wasm and "switch" in builds:
            for jt in ([], ["-fno-jump-tables"]):
                w = os.path.join(d, "switch%s.wasm" % ("_njt" if jt else ""))
                b = subprocess.run([WASI + "/bin/clang", *WASM, *jt, "-I", RT, os.path.join(d, "switch.c"), "-o", w, "-lm"], capture_output=True, text=True)
                tag = "%s switch wasm%s" % (name, " nojt" if jt else "")
                if b.returncode: print("FAIL %s: %s" % (tag, b.stderr[-300:])); bad += 1; continue
                r = run(["wasmtime", "run", w])
                if r.stdout + r.stderr == want: print("ok   " + tag); ok += 1
                else: print("DIFF " + tag + ": " + (r.stdout + r.stderr)[:200]); bad += 1
    shutil.rmtree(tmp, ignore_errors=True)
    print("casesw: %d ok, %d failures" % (ok, bad))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
