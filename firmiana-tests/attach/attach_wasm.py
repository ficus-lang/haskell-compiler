#!/usr/bin/env python3
"""W1 (docs/WASM-DESIGN.md section 8): the attach suite's C programs on WebAssembly.

Every RUN case of expected.tsv whose third column names c (c, js+c, c+js) is built with
`make <main> --target=wasm --output=x.wasm` (the counted default, the wasi-sdk of WASI_SDK_PATH) and run under wasmtime with
its default max-wasm-stack. Its stdout must equal the case's expected.out and the exit status must be 0. A program that traps
on the engine stack is KNOWN only when it is listed in KNOWN below; the run then measures the engine stack it needs (the
smallest max-wasm-stack that passes) and prints it, so a depth problem is listed, not hidden.

  python3 firmiana-tests/attach/attach_wasm.py --elm BIN [--only a,b] [-j 4]
  env: WASI_SDK_PATH (required; without it the step prints SKIP and exits 0), WASMTIME
Exit status 1 when a case fails (or a KNOWN case passes: remove it from KNOWN).
"""
import argparse, concurrent.futures as cf, json, os, re, shutil, signal, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import attach   # noqa: E402  (CASES, main_file, elm_json, run, mkhome)
import workerhome  # noqa: E402  GATES-speed: one ELM_HOME per worker thread
import gatecache   # noqa: E402  GATES-speed: the link of the program is keyed by the shim clang of gatecache.wasi_shim; a hit skips it and the run
CACHED = gatecache.Counter()
SHIM = None        # the shim SDK directory (main), None when the cache is off

# cases that need more engine stack than wasmtime's default: id -> why (the measured need is printed by the run)
KNOWN = {
}

STACK_TRAP = re.compile(r"call stack exhausted|stack overflow|wasm trap: call stack", re.I)


def wasmtime_cmd(wasm, stack=None):
    cmd = [os.environ.get("WASMTIME", "wasmtime"), "run"]
    if stack: cmd += ["-W", "max-wasm-stack=%d" % stack]
    return cmd + [wasm]


def check(wasm, exp, stack=None):
    try:
        p = subprocess.run(wasmtime_cmd(wasm, stack), capture_output=True, text=True, errors="replace", timeout=300)
    except subprocess.TimeoutExpired:
        return "FAIL", "timeout"
    if p.returncode != 0:
        if STACK_TRAP.search(p.stderr): return "STACK", "engine stack exhausted"
        return "FAIL", "exit status %d %s" % (p.returncode, p.stderr.strip()[-300:])
    if p.stdout != exp: return "FAIL", "output %r" % p.stdout[:300]
    return "SAME", ""


def measure_stack(wasm, exp):
    """the smallest max-wasm-stack (bytes, to 64 KiB) with which the program passes, or None above 1 GiB"""
    lo, hi = 512 * 1024, 1024 * 1024
    while check(wasm, exp, hi)[0] != "SAME":
        lo, hi = hi, hi * 2
        if hi > 1 << 30: return None
    while hi - lo > 64 * 1024:
        mid = (lo + hi) // 2 // 4096 * 4096
        if check(wasm, exp, mid)[0] == "SAME": hi = mid
        else: lo = mid
    return hi


def one(case, elm, home):
    src = os.path.join(attach.CASES, case)
    meta = json.load(open(os.path.join(src, "case.json"))) if os.path.exists(os.path.join(src, "case.json")) else {}
    main = "src/" + attach.main_file(src, meta)
    work = tempfile.mkdtemp(prefix="attachw-", dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    try:
        dst = os.path.join(work, "p"); os.makedirs(dst)
        shutil.copytree(src, os.path.join(dst, "src"))
        json.dump(attach.elm_json(meta.get("deps", [])), open(os.path.join(dst, "elm.json"), "w"))
        exp = open(os.path.join(src, "expected.out"), encoding="utf-8").read()
        wasm = os.path.join(dst, "x.wasm")
        env = dict(os.environ, ELM_HOME=home)
        if SHIM and case not in KNOWN and not gatecache.uses_host_state(src):
            # the harness part of the key; the shim adds the C, the flags and the clang
            env.update(WASI_SDK_PATH=SHIM, GATECACHE_EXTRA="|".join([gatecache.file_digest(os.path.abspath(__file__)), gatecache.tool_version(wasmtime_cmd("")[0]),
                                                                       gatecache.key("exp", [("exp", exp)]), "attach-wasm"]))
        rc, out = attach.run([elm, "make", main, "--target=wasm", "--output=" + wasm], dst, env, 300)
        if rc != 0 or not os.path.exists(wasm):
            return "FAIL", "build: " + out.strip().replace("\n", " ")[-400:]
        if os.path.exists(wasm + ".gatehit"):
            CACHED.add(); return "SAME", ""
        st, detail = check(wasm, exp)
        if st == "SAME" and os.path.exists(wasm + ".gatekey"): gatecache.put(open(wasm + ".gatekey").read().strip(), case=case)
        if st == "STACK":
            need = measure_stack(wasm, exp)
            depth = ("needs max-wasm-stack %d KiB" % (need // 1024)) if need else "fails at 1 GiB too"
            st, detail = ("KNOWN", depth + "; " + KNOWN[case]) if case in KNOWN else ("FAIL", "engine stack exhausted, " + depth)
        elif st == "SAME" and case in KNOWN:
            st, detail = "FAIL", "listed in KNOWN but passes: remove it"
        return st, detail
    finally:
        shutil.rmtree(work, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--elm", required=True); ap.add_argument("--only"); ap.add_argument("-j", type=int, default=4)
    a = ap.parse_args()
    if not os.environ.get("WASI_SDK_PATH"):
        print("attach-wasm: SKIP (WASI_SDK_PATH is not set)"); return 0
    elm = os.path.abspath(a.elm)
    global SHIM
    SHIM = gatecache.wasi_shim(os.environ["WASI_SDK_PATH"])
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    ids = []
    for line in open(os.path.join(HERE, "expected.tsv"), encoding="utf-8"):
        if line.startswith("#") or not line.strip(): continue
        f = line.rstrip("\n").split("\t") + ["", ""]
        if f[1] == "RUN" and "c" in f[2].split("+"): ids.append(f[0])
    ids.sort()
    if a.only:
        want = a.only.split(","); ids = [i for i in ids if i in want]
    home = tempfile.mkdtemp(prefix="attachw-home-", dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    attach.mkhome.make(home)
    wh = workerhome.Homes(home)
    counts = {"SAME": 0, "KNOWN": 0, "FAIL": 0}; failed = []
    try:
        with cf.ThreadPoolExecutor(a.j) as ex:
            futs = {i: ex.submit(wh.wrap(one), i, elm, home) for i in ids}
            for i in ids:
                st, detail = futs[i].result()
                counts[st] += 1
                if st == "FAIL": failed.append(i)
                print("%-6s %-30s %s" % (st, i, detail), flush=True)
    finally:
        wh.cleanup()
        shutil.rmtree(home, ignore_errors=True)
    tail = "attach-wasm: %d programs, %d same, %d known" % (len(ids), counts["SAME"], counts["KNOWN"])
    print(tail + (", %d failed: %s" % (counts["FAIL"], ", ".join(failed[:10])) if failed else ", all same or known") + CACHED.suffix())
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
