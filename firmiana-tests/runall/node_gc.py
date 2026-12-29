#!/usr/bin/env python3
"""The wasm step's leg under node: run_wasi.mjs runs a program whose memory grows past 32 MB between WASI writes.

node's node:wasi crashes on that (SIGSEGV, a GC inside a V8 fast API call; see firmiana-tools/wasm/run_wasi.mjs, which turns those calls off).
node_gc.c is plain C, so a failure here is the runner or node, not a Firmiana program. AL-1's note has the measurements.

  node_gc.py          exit 0 and "node: ok", or 1 and "node: FAIL ..."; needs WASI_SDK_PATH and node ($NODE)"""
import os, shutil, subprocess, sys, tempfile
sys.path.append(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import nocore
HERE = os.path.dirname(os.path.abspath(__file__))
RUNS = 3


def run(node_cmd):
    """(ok, message) of RUNS runs; node_cmd: the command for a .wasm file (wasm.node_cmd)"""
    sdk = os.environ["WASI_SDK_PATH"]
    if shutil.which(os.environ.get("NODE", "node")) is None: return False, "no node"
    d = tempfile.mkdtemp(prefix="nodegc.", dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    try:
        out = os.path.join(d, "node_gc.wasm")
        p = subprocess.run([sdk + "/bin/clang", "--target=wasm32-wasip1", "--sysroot=" + sdk + "/share/wasi-sysroot", "-O2",
                            os.path.join(HERE, "node_gc.c"), "-o", out], capture_output=True, text=True)
        if p.returncode: return False, "build: " + p.stderr[-300:]
        for i in range(RUNS):
            p = subprocess.run(node_cmd(out), capture_output=True, text=True, timeout=120,
                               preexec_fn=nocore.limit)
            if p.returncode or p.stdout.count("x\n") != 4000 or "\ndone " not in p.stdout:
                return False, "run %d: exit %d, %d writes %s" % (i + 1, p.returncode, p.stdout.count("x\n"), p.stderr[-200:].strip())
        return True, "%d runs of node_gc.c" % RUNS
    finally:
        shutil.rmtree(d, ignore_errors=True)


if __name__ == "__main__":
    sys.path.insert(0, HERE)
    import wasm
    ok, msg = run(wasm.node_cmd)
    print("node: %s (%s)" % ("ok" if ok else "FAIL", msg)); sys.exit(0 if ok else 1)
