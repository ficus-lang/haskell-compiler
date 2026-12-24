#!/usr/bin/env python3
"""W0 (docs/WASM-DESIGN.md section 7): the WASM golden step of the acceptance subset.

Every test of suite.json with a .fic source is built with `ficus make --target=wasm --output=NAME.wasm` (a WASI command, the
wasi-sdk of WASI_SDK_PATH) and run under wasmtime with its default max-wasm-stack, so depth problems show. Its stdout,
normalized as run_all.py normalizes the C output, must equal golden/<test>.txt, and the exit status must be 0 (no object
still live). A program that traps on the engine stack is KNOWN only when it is listed in KNOWN below; the step then measures
the engine stack it needs (the smallest max-wasm-stack that passes, by doubling and bisection) and prints it.

  run.sh COMPILER --wasm [--only a,b] [--node] [--work DIR]       (or: wasm.py --elm COMPILER ...)
  env: WASI_SDK_PATH (required; without it the step prints SKIP and exits 0), ELM_HOME (package cache), WASMTIME, NODE
"""
import argparse, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import node_gc  # noqa: E402  (the leg under node: node_gc.py)
import run_all  # noqa: E402  (normalize_c; run_all.py is the link to targets/run_all.py)

NODE_RUNNER = os.path.join(HERE, "..", "..", "ficus-tools", "wasm", "run_wasi.mjs")

# tests that need more engine stack than wasmtime's default: name -> why (the measured need is printed by the run)
KNOWN = {
}

STACK_TRAP = re.compile(r"call stack exhausted|stack overflow|wasm trap: call stack", re.I)


def sh(cmd, cwd=None, env=None, timeout=900):
    try:
        p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"


def project_root(src):
    d = os.path.dirname(src)
    while not os.path.exists(os.path.join(d, "elm.json")) and d != "/":
        d = os.path.dirname(d)
    return d


def tests_with_fic(only=None):
    import json
    cfg = json.load(open(os.path.join(HERE, "suite.json")))
    ts = [t for t in cfg["tests"] if t.get("fic") and os.path.exists(os.path.join(HERE, t["fic"]))]
    if only:
        want = set(only.split(","))
        ts = [t for t in ts if t["name"] in want]
    return ts


def golden(t):
    """the reference lines of test t (golden/<name>.txt, as run_all.py reads it), or None"""
    p = os.path.join(HERE, "golden", t["name"] + ".txt")
    return open(p, encoding="utf-8").read().split("\n")[:-1] if os.path.exists(p) else None


def build_wasm(compiler, src, out, env=None):
    """ficus make --target=wasm --output=OUT for the .fic source SRC; returns (ok, message, c_file)"""
    root = project_root(src)
    rc, so, se = sh([compiler, "make", os.path.relpath(src, root), "--target=wasm", "--output=" + out], cwd=root, env=env)
    cfile = os.path.join(root, "elm-stuff", "ficus-native", os.path.basename(out) + ".c")
    if rc != 0 or not os.path.exists(out):
        return False, (se or so)[-600:], cfile
    return True, "", cfile


def wasmtime_cmd(wasm, stack=None):
    cmd = [os.environ.get("WASMTIME", "wasmtime"), "run"]
    if stack: cmd += ["-W", "max-wasm-stack=%d" % stack]
    return cmd + [wasm]


def node_cmd(wasm):
    return [os.environ.get("NODE", "node"), "--no-warnings", NODE_RUNNER, wasm]


def check(t, cmd, ref):
    rc, out, err = sh(cmd)
    if rc == 124: return "FAIL", "timeout"
    if rc != 0:
        if STACK_TRAP.search(err): return "STACK", "engine stack exhausted"
        return "FAIL", "exit status %d %s" % (rc, err.strip()[-300:])
    lines = run_all.normalize_c(out, t["c"].get("sub", []))
    if lines != ref:
        d = next(((a, b) for a, b in zip(ref + [None] * 9, lines + [None] * 9) if a != b), None)
        return "FAIL", ("output differs: expected %r, got %r" % d) if d else "length differs"
    return "SAME", ""


def measure_stack(t, wasm, ref):
    """the smallest max-wasm-stack (bytes, to 64 KiB) with which the program passes, or None above 1 GiB"""
    lo, hi = 512 * 1024, 1024 * 1024
    while check(t, wasmtime_cmd(wasm, hi), ref)[0] != "SAME":
        lo, hi = hi, hi * 2
        if hi > 1 << 30: return None
    while hi - lo > 64 * 1024:
        mid = (lo + hi) // 2 // 4096 * 4096
        if check(t, wasmtime_cmd(wasm, mid), ref)[0] == "SAME": hi = mid
        else: lo = mid
    return hi


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--elm", required=True, help="the ficus compiler binary")
    ap.add_argument("--only")
    ap.add_argument("--node", action="store_true", help="also run each program under node's WASI (second engine)")
    ap.add_argument("--work", help="directory for the .wasm files (default: a temporary directory, removed)")
    a = ap.parse_args()
    if not os.environ.get("WASI_SDK_PATH"):
        print("wasm: SKIP (WASI_SDK_PATH is not set)"); return 0
    compiler = os.path.abspath(a.elm)
    work = a.work or tempfile.mkdtemp(prefix="wasm.", dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    os.makedirs(work, exist_ok=True)
    built = {}
    counts = {"SAME": 0, "KNOWN": 0, "FAIL": 0}
    try:
        for t in tests_with_fic(a.only):
            src = os.path.normpath(os.path.join(HERE, t["fic"]))
            if src not in built:
                wasm = os.path.join(work, os.path.splitext(os.path.basename(src))[0].lower() + ".wasm")
                built[src] = (wasm,) + build_wasm(compiler, src, wasm)[:2]
            wasm, ok, msg = built[src]
            ref = golden(t)
            if not ok:
                st, detail = "FAIL", "build: " + msg.strip().replace("\n", " ")[:400]
            elif ref is None:
                st, detail = "FAIL", "no golden file"
            else:
                st, detail = check(t, wasmtime_cmd(wasm), ref)
                if st == "STACK":
                    need = measure_stack(t, wasm, ref)
                    depth = ("needs max-wasm-stack %d KiB" % (need // 1024)) if need else "fails at 1 GiB too"
                    st, detail = ("KNOWN", depth) if t["name"] in KNOWN else ("FAIL", "engine stack exhausted, " + depth)
                if st == "SAME" and a.node:
                    nst, nd = check(t, node_cmd(wasm), ref)
                    if nst != "SAME": st, detail = ("FAIL", "node: " + nd)
            if st == "SAME" and t["name"] in KNOWN: detail = "listed in KNOWN but passes: remove it"
            counts[st] += 1
            print("%-7s %-22s %s" % (st, t["name"], detail), flush=True)
        nok, nmsg = node_gc.run(node_cmd)
        print("%-7s %-22s %s" % ("SAME" if nok else "FAIL", "node_gc (node)", nmsg), flush=True)
    finally:
        if not a.work: shutil.rmtree(work, ignore_errors=True)
    total = sum(counts.values())
    if not nok: counts["FAIL"] += 1                    # node_gc is not one of the programs counted
    tail = "wasm: %d programs, %d same, %d known" % (total, counts["SAME"], counts["KNOWN"])
    print(tail + (", %d failed" % counts["FAIL"] if counts["FAIL"] else ", all same or known"))
    return 1 if counts["FAIL"] else 0


if __name__ == "__main__":
    sys.exit(main())
