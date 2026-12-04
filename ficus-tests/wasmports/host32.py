"""WEB-size2: the size caps of the host value builders (runtime/fic_ports.h) on wasm32. The program effects3/src/E3Api.fic, built to C
(--rc), linked with wasi-sdk to the host host32/host_sizes.c at -O2 with -DFIC_STATS -DFIC_DROP_ALL, under wasmtime: every check passes
and nothing is alive at the end. Used by run.py (the wasm-ports gate step)."""
import os, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
STACK = 8388608                                       # terminal/src/Wasm.hs stackSize
NAME = "host32-sizes@wasmtime"


def build(elm, elm_home, tmp):
    """the wasm file, or (None, the message); `tmp` holds a copy of effects3 (run.py)"""
    out = os.path.join(tmp, "host32")
    c = os.path.join(out, "E3Api.c")
    p = subprocess.run([os.path.abspath(elm), "make", "src/E3Api.fic", "--rc", "--output=" + c], cwd=os.path.join(tmp, "effects3"),
                       env=dict(os.environ, ELM_HOME=elm_home), capture_output=True)
    if p.returncode != 0 or not os.path.exists(c):
        return None, (p.stdout + p.stderr).decode()[-400:]
    sdk = os.environ["WASI_SDK_PATH"]
    wasm = os.path.join(out, "sizes.wasm")
    p = subprocess.run([os.path.join(sdk, "bin", "clang"), "--target=wasm32-wasip1", "--sysroot=" + os.path.join(sdk, "share", "wasi-sysroot"),
                        "-std=c99", "-ffp-contract=off", "-O2", "-DFIC_NO_BIG_STACK", "-DFIC_RC", "-DFIC_STATS", "-DFIC_DROP_ALL",
                        "-DFIC_HOST_MAIN=sizes_main", "-Wl,--stack-first", "-Wl,-z,stack-size=%d" % STACK, "-I", out, c,
                        os.path.join(HERE, "host32", "host_sizes.c"), "-o", wasm, "-lm"], capture_output=True)
    if p.returncode != 0:
        return None, (p.stdout + p.stderr).decode()[-400:]
    return wasm, ""


def run_case(wasm):
    r = subprocess.run([os.environ.get("WASMTIME", "wasmtime"), "run", wasm], capture_output=True, timeout=300)
    out, err = r.stdout.decode(), r.stderr.decode()
    ok = r.returncode == 0 and out.startswith("sizes: checks failed: 0\n") and "FIC_DROP_ALL:" in err and " 0 bad" in err
    return (ok, NAME + ": the builders' size caps on wasm32", "exit %d\n--- stdout\n%s\n--- stderr\n%s" % (r.returncode, out[-600:], err[-600:]))
