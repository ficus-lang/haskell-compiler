"""Native C compiler guard (W1): a wasi-sdk directory early in PATH makes plain `clang` a wasm32 cross compiler, and the
native legs (attach, derive, examples) then fail for the wrong reason. require_native() stops the run with a clear message."""
import shutil, subprocess, sys

MSG = "FAIL clang targets wasm32: put the native clang first in PATH"


def require_native(ccs=("clang",)):
    for cc in ccs:
        if shutil.which(cc) is None: continue
        try:
            m = subprocess.run([cc, "-dumpmachine"], capture_output=True, text=True, timeout=30).stdout
        except (OSError, subprocess.TimeoutExpired):
            continue
        if "wasm32" in m:
            print(MSG if cc == "clang" else MSG.replace("clang", cc), flush=True)
            sys.exit(2)
