"""W4 (docs/WASM-DESIGN.md section 5): the wasmer leg of the wasm-bench step, report only.

The same .wasm that wasmtime runs is timed under `wasmer run` (5.0.4 measured) when wasmer is found ($WASMER or PATH).
Its ratio wasmer/wasmtime is printed and kept in the results JSON, but it is never compared with the baseline (no WORSE
line): a second engine's speed is information, not a regression of the compiler.
"""
import os, shutil

RATIO = ("wasmer/wasmtime", "wasmer", "wasmtime")


def cmd(wasm):
    """the command that runs WASM under wasmer, or None when wasmer is not installed"""
    exe = os.environ.get("WASMER") or shutil.which("wasmer")
    return [exe, "run", wasm] if exe else None
