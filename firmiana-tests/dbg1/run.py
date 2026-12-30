#!/usr/bin/env python3
"""DBG-1 (packages request 12): Elm.Kernel.Debug.toString (and .log) written in elm-explorations/test are Debug.toString and
Debug.log (AST.KernelDebug), and Test.Runner.runThunk calls the thunk and wraps it in Ok (overlay/FmnOverlay.elm).

src/KernelLog.elm: Elm.Kernel.Debug.log written in a package (see PATCHED).
src/ExpectEqual.elm: the message of a failing Expect.equal, and a test run through Test.Runner (one passing and one failing test),
against Elm's output (expected/ExpectEqual.out, made by --regen with elm0193 and node). Built by Firmiana:
  --rc to C: gcc and clang -O2 -Wall -Wextra -pedantic (no diagnostics); gcc with ASan/UBSan and -DFMN_STATS (0 live
  objects at the end); without --rc to C: gcc; --target=wasm with and without --rc: run under wasmtime.
Each leg's output (stdout and stderr, FMN_STATS lines removed) must equal Elm's. Programs run in a 4 GB cgroup, one at a time.

usage: run.py --elm BIN --safe SAFE --elm-home DIR [--no-wasm] [--regen --elm-ref ELM0193] [--only a,b]
"""
import argparse, json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
RT = os.path.abspath(os.path.join(REPO, "..", "targets", "c"))
CASES = ["ExpectEqual", "KernelLog"]
# KernelLog: no published package writes Elm.Kernel.Debug.log, so a private copy of ELM_HOME has Test.Internal.toString log
# its value with the kernel first (Elm and Firmiana build the same patched package)
PATCHED = {"KernelLog": ("Test/Internal.elm", "toString =\n    Elm.Kernel.Debug.toString\n",
                         "toString x =\n    Elm.Kernel.Debug.toString (Elm.Kernel.Debug.log \"kernel\" x)\n")}
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5", "elm/json": "1.1.4", "elm/random": "1.0.0", "elm-explorations/test": "2.2.1"},
                             "indirect": {"elm/bytes": "1.0.8", "elm/html": "1.0.1", "elm/time": "1.0.0", "elm/virtual-dom": "1.0.6"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}
WARN = ["-std=c99", "-pedantic", "-Wall", "-Wextra", "-Wno-unused-function", "-ffp-contract=off", "-O2"]
SAN = ["-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g", "-DFMN_NO_POOL", "-Wno-maybe-uninitialized", "-DFMN_STATS"]
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "timeout", "-k", "5", "120"]


def project(d, name):
    os.makedirs(os.path.join(d, "src"), exist_ok=True)
    with open(os.path.join(d, "elm.json"), "w") as f: json.dump(ELM_JSON, f, indent=4)
    shutil.copy(os.path.join(HERE, "src", name + ".elm"), os.path.join(d, "src", name + ".elm"))
    return "src/" + name + ".elm"


def patched_home(home, dest, name):
    shutil.copytree(home, dest, symlinks=True)
    pkg = os.path.join(dest, "0.19.3", "packages", "elm-explorations", "test", "2.2.1")
    rel, old, new = PATCHED[name]
    path = os.path.join(pkg, "src", rel)
    text = open(path).read()
    assert text.count(old) == 1, "patch of %s does not apply" % rel
    open(path, "w").write(text.replace(old, new))
    for f in os.listdir(pkg):
        if f.startswith("artifacts"): os.remove(os.path.join(pkg, f))
    return dest


def native_env():
    path = ":".join(p for p in os.environ.get("PATH", "").split(":") if "wasi-sdk" not in p)     # W1: wasi clang first on PATH
    return dict(os.environ, PATH=path)


def output(r):
    return "".join(l for l in (r.stdout + r.stderr).splitlines(True) if not l.startswith("FMN_STATS"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--safe", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--no-wasm", action="store_true"); ap.add_argument("--regen", action="store_true"); ap.add_argument("--elm-ref")
    ap.add_argument("--only")
    a = ap.parse_args()
    only = set(a.only.split(",")) if a.only else None
    env = dict(native_env(), ELM_HOME=os.path.abspath(a.elm_home))
    os.makedirs(os.path.join(HERE, "expected"), exist_ok=True)
    tmp = tempfile.mkdtemp(prefix="dbg1-", dir=os.environ.get("CLAUDE_CODE_TMPDIR") or os.environ.get("TMPDIR"))
    bad = ok = 0
    for name in CASES:
        if only and name not in only: continue
        exp_path = os.path.join(HERE, "expected", name + ".out")
        env = dict(native_env(), ELM_HOME=os.path.abspath(a.elm_home))
        if name in PATCHED: env["ELM_HOME"] = patched_home(env["ELM_HOME"], os.path.join(tmp, "home-" + name), name)
        if a.regen:
            d = os.path.join(tmp, "elm-" + name); src = project(d, name)
            p = subprocess.run([a.elm_ref, "make", src, "--output=x.js"], cwd=d, env=env, capture_output=True, text=True)
            if p.returncode: print("FAIL %s: elm %s" % (name, (p.stdout + p.stderr)[-300:])); bad += 1; continue
            r = subprocess.run(["node", "-e", "require('./x.js').Elm.%s.init()" % name], cwd=d, capture_output=True, text=True)
            open(exp_path, "w").write("".join(l for l in (r.stdout + r.stderr).splitlines(True) if not l.startswith("Compiled in DEV mode"))); print("regen %s" % name)
        want = open(exp_path).read()
        d = os.path.join(tmp, name); src = project(d, name)
        outs = [("rc.c", ["--rc"]), ("norc.c", [])] + ([] if a.no_wasm else [("rc.wasm", ["--rc", "--target=wasm"]), ("norc.wasm", ["--target=wasm"])])
        built = set()
        for out, flags in outs:
            p = subprocess.run([a.safe, a.elm, "make", src, "--output=" + out, *flags], cwd=d, env=env, capture_output=True, text=True)
            if p.returncode: print("FAIL %s %s: compiler %s" % (name, out, (p.stdout + p.stderr)[-400:])); bad += 1; continue
            built.add(out)
        legs = [("rc.c", "gcc", WARN), ("rc.c", "clang", WARN), ("rc.c", "gcc", WARN + SAN), ("norc.c", "gcc", WARN)]
        runs = []
        for c, cc, flags in legs:
            if c not in built: continue
            san = len(flags) > len(WARN)
            exe = os.path.join(d, "%s_%s%s" % (c[:-2], cc, "_san" if san else ""))
            b = subprocess.run([cc, *flags, "-I", RT, os.path.join(d, c), "-o", exe, "-lm"], capture_output=True, text=True, env=env)
            tag = "%s %s %s%s" % (name, c, cc, " san" if san else "")
            if b.returncode or b.stderr: print("FAIL %s: %s" % (tag, b.stderr[-400:])); bad += 1; continue
            runs.append((tag, [exe], san))
        for w in ("rc.wasm", "norc.wasm"):
            if w in built: runs.append(("%s %s wasmtime" % (name, w), [os.environ.get("WASMTIME", "wasmtime"), "run", os.path.join(d, w)], False))
        for tag, cmd, san in runs:
            r = subprocess.run(CAP + cmd, capture_output=True, text=True, env=env)
            if r.returncode: print("FAIL %s: exit %d %s" % (tag, r.returncode, r.stderr[-400:])); bad += 1
            elif output(r) != want: print("DIFF %s: %s" % (tag, output(r)[:300])); bad += 1
            elif san and not any(l.startswith("FMN_STATS") and " live 0 " in l for l in r.stderr.splitlines()):
                print("FAIL %s: not 0 live objects at the end: %s" % (tag, r.stderr[-300:])); bad += 1
            else: print("ok   " + tag); ok += 1
    shutil.rmtree(tmp, ignore_errors=True)
    print("dbg1: %d ok, %d failures" % (ok, bad))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
