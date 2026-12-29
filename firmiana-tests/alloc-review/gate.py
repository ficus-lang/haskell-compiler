#!/usr/bin/env python3
"""ALLOC-FIX, the gate step allocsize: a full memory and sizes that do not fit end with "Firmiana: out of memory"; threads need 8 byte pointers.

  python3 firmiana-tests/alloc-review/gate.py --elm BIN --elm-home H [--no-wasm] [--runtime DIR]

Native: oom.c with 300 MB of address space, for the pools of one thread, of several threads and without bitmaps. wasm32: oom.c with 32 MB, wrap32.c for
the last sizes under 4 GB, link32.c (must not compile with threads), Join32.fmn. No run touches more than 300 MB. --runtime: another runtime/ (a test
of the test)."""
import argparse, os, resource, shutil, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.append(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import nocore
p = argparse.ArgumentParser(); p.add_argument("--elm", required=True); p.add_argument("--elm-home", required=True); p.add_argument("--no-wasm", action="store_true"); p.add_argument("--runtime", default=os.path.join(HERE, "..", "..", "runtime"))
a = p.parse_args(); a.elm = os.path.abspath(a.elm); ok = bad = 0
tmp = tempfile.mkdtemp(prefix="allocsize-", dir=os.environ.get("CLAUDE_CODE_TMPDIR") or os.environ.get("TMPDIR"))
WASI = os.path.join(os.environ.get("WASI_SDK_PATH", "/opt/wasi-sdk"), "bin", "clang"); WT = [os.environ.get("WASMTIME", "wasmtime"), "run"]
def limit():
    resource.setrlimit(resource.RLIMIT_AS, (300 << 20, 300 << 20)); nocore.limit()
def sh(cmd, **k): return subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=50, **k)
def check(name, good, why=""):
    global ok, bad
    if good: ok += 1; print("ok   " + name)
    else: bad += 1; print("FAIL %s: %s" % (name, " | ".join(why.strip().splitlines()[:4])[:400]))
def cc(out, src, cmd):
    r = sh(cmd + ["-w", "-O2", "-I", a.runtime, os.path.join(HERE, src), "-o", os.path.join(tmp, out), "-lm"]); return r.returncode == 0, r.stderr
def stops(r, out):      # the message, what was printed before it, and the abort (134: wasmtime's, for the trap)
    return r.stdout == out and r.stderr.startswith("Firmiana: out of memory\n") and r.returncode in (-6, 134), "exit %d, stdout %r, stderr %r" % (r.returncode, r.stdout[:60], r.stderr[:200])
WAYS = ["cells", "malloc", "huge", "push", "grow", "dstack", "vector", "regrow"]
SIZES = [("split", 2**29 - 2), ("lines", 2**29 - 2), ("indexes", 2**28 - 1), ("encode", 1431655765)]     # wasm32: 8, 8, 16 and 3 bytes for each byte, the first length that wrapped
builds = []     # name, source, command
for n, f in (("st", []), ("mt", ["-DFMN_MT", "-pthread"]), ("st-plain", ["-DFMN_NO_BITMAP_POOL"]), ("mt-plain", ["-DFMN_MT", "-DFMN_NO_BITMAP_POOL", "-pthread"]), ("st-nopool", ["-DFMN_NO_POOL"])): builds.append((n, "oom.c", ["gcc", "-std=gnu99"] + f))
if not a.no_wasm:
    w = [WASI, "--target=wasm32-wasip1"]
    builds += [("w-st", "oom.c", w), ("w-mt", "oom.c", w + ["-DFMN_MT"]), ("w-page", "oom.c", w + ["-DFMN_PAGE"]), ("wrap-st", "wrap32.c", w), ("wrap-mt", "wrap32.c", w + ["-DFMN_MT"]), ("wrap-page", "wrap32.c", w + ["-DFMN_PAGE"])]
def build(b):
    r = cc(b[0], b[1], b[2]); return b, r
def fmn():
    r = sh([a.elm, "make", "src/Join32.fmn", "--target=wasm", "--output=" + os.path.join(tmp, "join.wasm")], cwd=os.path.join(tmp, "p"), env=dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home))); return r.returncode == 0, r.stdout + r.stderr
try:
    shutil.copytree(HERE, os.path.join(tmp, "p"), ignore=shutil.ignore_patterns("elm-stuff", "__pycache__"))
    runs = []     # name, command, what stdout must be, native
    with ThreadPoolExecutor(2) as ex:
        j = None if a.no_wasm else ex.submit(fmn)
        for (n, src, _), (good, why) in ex.map(build, builds):
            if not good: check("build " + n, False, why); continue
            exe = os.path.join(tmp, n)
            if src == "wrap32.c":
                runs += [("%s, 4 GB less %d" % (n, k), WT + ["-W", "max-memory-size=33554432", exe, str(k)], "") for k in range(33, 42)]
            elif n.startswith("w-"):
                runs += [("%s %s" % (n, x), WT + ["-W", "max-memory-size=33554432", exe, x], "before ") for x in WAYS]
                runs += [("%s %s" % (n, x), WT + ["-W", "max-memory-size=33554432", exe, x, str(k)], "before ") for x, k in SIZES]
            else: runs += [("%s %s" % (n, x), [exe, x], "before ") for x in WAYS]
        if j:
            good, why = j.result(); check("Join32 builds", good, why)
            if good: runs += [("Join32, 4 GB less %d" % k, WT + ["-W", "max-memory-size=67108864", os.path.join(tmp, "join.wasm"), str(k)], "") for k in (30, 34, 40, 60)]
        for (n, _, out), r in zip(runs, ex.map(lambda x: sh(x[1], preexec_fn=None if x[1][0] == WT[0] else limit), runs)): check(n, *stops(r, out))
    if not a.no_wasm:
        good, why = cc("link", "link32.c", [WASI, "--target=wasm32-wasip1-threads", "-pthread"]); check("threads with 4 byte pointers do not compile", not good and "threads_need_8_byte_pointers" in why, why or "it compiled")
    good, why = cc("link64", "link32.c", ["gcc", "-pthread"]); check("threads with 8 byte pointers", good and sh([os.path.join(tmp, "link64")]).returncode == 0, why)
finally: shutil.rmtree(tmp, ignore_errors=True)
print("allocsize: %d ok, %d failures" % (ok, bad)); sys.exit(bad != 0)
