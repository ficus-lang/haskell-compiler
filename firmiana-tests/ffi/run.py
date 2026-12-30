#!/usr/bin/env python3
"""run.py -- the FFI-a1 cases (docs/FFI-DESIGN.md FFI-D12): pure `extern` declarations in .fmn modules.  Standard library only.

  python3 firmiana-tests/ffi/run.py [--elm bin/elmficFA1] [--only a,b] [-j N] [-v]

Each case is cases/<id>/ with its modules (Main.fmn, ...) and a case.json (optional) whose "kind" is
  run        (default) compiled to C with --no-rc (gcc -O2) and with --rc (gcc -O1, ASan+UBSan, FMN_STATS, FMN_NO_POOL), linked with
             fixture/fixture.c (compiled with -Wall -Wextra -Werror against runtime/fmn_ffi.h); stdout must equal expected.out (hand
             computed from the fixture's C), the exit code must equal "exit" (default 0), stderr must contain "stderr" (if given), and
             the counted run must end with 0 live objects (when it exits 0); FFI-e2: "rc_stderr" must be in the counted run's stderr
             (its FMN_STATS lines); "tsan": true adds a counted build under ThreadSanitizer (gcc -O1, FMN_STATS), same checks, no
             report (--no-tsan to skip); "wasm": "reject" expects the --target=wasm compile to fail with the FFI-e2 refusal;
  reject     the C compile (--rc) must fail and its output must contain every line of expected.err;
  js-reject  the JavaScript compile must fail and its output must contain every line of expected.err;
  js-run     the JavaScript compile must succeed and node's stdout must equal expected.out;
  elm-same   a .elm module: the compiler's report must be the one of bin/elm0193 (from its first `-- ` line), byte for byte; with
             "hint": true (FFI-e1) the ELM-STRICT hint line must follow it (it is removed before the comparison).

The man-* cases (FFI-a2: the "firmiana" object of the manifest, the link of `make --output=NAME` / `run`, `<c>.ffi.json`, the
round trip of `install`, the GMP trial on gcc and tcc) are tables in manifest.py. The inc-* cases (FFI-inc: fmn_ffi.h from
<bin>/../share/firmiana/include) are in inc.py, the check-* cases (FFI-CHECK: a shim of another signature) in check.py.
"""
import argparse, json, os, resource, shutil, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "attach"))
import attach, mkhome
import manifest
import inc
import check

ROOT = attach.ROOT
RT = os.path.join(HERE, "..", "..", "runtime")
FIXTURE = os.path.join(HERE, "fixture", "fixture.c")
CC = os.environ.get("CC", "gcc")
SAN = ["-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g"]


def setup(src, dst, deps=()):
    os.makedirs(dst)
    shutil.copytree(src, os.path.join(dst, "src"), ignore=shutil.ignore_patterns("case.json", "*.md", "expected.out", "expected.err"))
    ej = attach.elm_json(list(deps))     # FFI-b: "deps" of case.json (a direct dependency is not also indirect)
    for name in ej["dependencies"]["direct"]: ej["dependencies"]["indirect"].pop(name, None)
    json.dump(ej, open(os.path.join(dst, "elm.json"), "w"))


def main_file(d):
    return "src/Main.fmn" if os.path.exists(os.path.join(d, "src", "Main.fmn")) else "src/Main.elm"


def report(out):
    i = out.find("-- ")
    return out[i:] if i >= 0 else out


def expected_lines(src):
    return [t for t in open(os.path.join(src, "expected.err")).read().splitlines() if t]


RAW_LOG = os.environ.get("FFI_RAW_LOG") or os.path.join(tempfile.gettempdir(), "ffi-elm-same-raw.log")


def raw_log(cid, what, orc, ours, frc, ref):
    """R2 #9: appends both raw outputs of an elm-same case to RAW_LOG (--raw-log); returns its path"""
    import datetime
    with _RAW_LOCK:
        with open(RAW_LOG, "a") as f:
            f.write("=== %s %s %s\n--- ours (exit %s)\n%s\n--- elm0193 (exit %s)\n%s\n" % (datetime.datetime.now().isoformat(timespec="seconds"),
                    cid, what, orc, ours, frc, ref))
    return RAW_LOG


import threading
_RAW_LOCK = threading.Lock()


def one_manifest(cid, elm):
    work = tempfile.mkdtemp(prefix="ffi-")
    home = os.path.join(work, "home"); mkhome.make(home)
    env = dict(os.environ, ELM_HOME=home, FIRMIANA_HOME=home)
    try:
        return manifest.one(cid, elm, work, env, attach.elm_json([]), os.path.join(ROOT, "bin", "elm0193"))
    except Exception as e:
        return ["EXCEPTION %r" % e]
    finally:
        if not os.environ.get("KEEP"): shutil.rmtree(work, ignore_errors=True)
        else: print("kept", work)


def one(cid, elm, verbose):
    if cid in manifest.CASES: return one_manifest(cid, elm)
    if cid in inc.CASES: return inc.one(cid, elm, WASM)
    if cid in check.CASES: return check.one(cid, elm, WASM)
    src = os.path.join(HERE, "cases", cid)
    spec = json.load(open(os.path.join(src, "case.json"))) if os.path.exists(os.path.join(src, "case.json")) else {}
    kind = spec.get("kind", "run")
    work = tempfile.mkdtemp(prefix="ffi-")
    home = os.path.join(work, "home"); mkhome.make(home)
    env = dict(os.environ, ELM_HOME=home)
    res = []
    try:
        d = os.path.join(work, "p"); setup(src, d, spec.get("deps", ()))
        main = main_file(d)
        if kind == "elm-same":
            r = os.path.join(work, "r"); setup(src, r)
            # GATES-speed: elm0193 in a home of its own (it shares the 0.19.3 artifact store with the Firmiana compiler otherwise)
            rhome = os.path.join(work, "home-ref"); mkhome.make(rhome)
            def both():
                o = attach.run([elm, "make", main, "--output=x.js"], d, env, limit=300)
                f = attach.run([os.path.join(ROOT, "bin", "elm0193"), "make", main, "--output=x.js"], r, dict(env, ELM_HOME=rhome), limit=300)
                return o, f
            (orc, ours), (frc, ref) = both()
            # R2 #9: neither output has a report (a `-- ` line): not a compiler answer (a scope that systemd-run could not start, a
            # timeout, elm0193's builder MVar error); both raw outputs go to a log file, and the case runs once more
            if "-- " not in ours and "-- " not in ref:
                log = raw_log(cid, "first try", orc, ours, frc, ref)
                (orc, ours), (frc, ref) = both()
                if "-- " not in ours and "-- " not in ref: raw_log(cid, "retry", orc, ours, frc, ref)
                res.append("elm-same retried once (no report in either output; raw outputs in %s): ok" % log)
            # FFI-e1: "hint": the ELM-STRICT hint line follows Elm's report (an `extern` is Firmiana syntax); it is checked, then removed
            hint = "Hint: This is Firmiana syntax; rename the file to .fmn"
            if spec.get("hint"):
                if hint not in ours: return ["ELM-SAME: no ELM-STRICT hint\n%s" % report(ours)[-1200:]]
                ours = "\n".join(l for l in ours.split("\n") if hint not in l)
            same = report(ours).rstrip() == report(ref).rstrip() and "-- " in ref
            return res + (["elm-same ok"] if same else ["ELM-SAME DIFFERS\n--- ours\n%s\n--- elm0193\n%s" % (report(ours)[-1200:], report(ref)[-1200:])])
        if kind in ("reject", "js-reject"):
            args = [elm, "make", main] + (["--output=x.c", "--rc"] if kind == "reject" else ["--output=x.js"])
            rc, out = attach.run(args, d, env, limit=300)
            missing = [t for t in expected_lines(src) if t not in out]
            if rc != 0 and not missing: return [kind + " ok"]
            return ["%s EXPECTED (rc %d, missing %s):\n%s" % (kind.upper(), rc, missing, out.strip()[-1500:])]
        exp = open(os.path.join(src, "expected.out")).read()
        if kind == "js-run":
            rc, out = attach.run([elm, "make", main, "--output=x.js"], d, env, limit=300)
            if rc != 0: return ["js COMPILE-FAIL:\n%s" % out.strip()[-1200:]]
            p = subprocess.run(["node", "-e", "require('./x.js').Elm.Main.init()"], cwd=d, capture_output=True, text=True, timeout=60)
            return ["js-run ok"] if p.stdout == exp else ["js-run DIFFERS\n--- got\n%s--- expected\n%s" % (p.stdout, exp)]
        want_exit = spec.get("exit", 0)
        for mode in ("--no-rc", "--rc"):
            rc, out = attach.run([elm, "make", main, "--output=x.c", mode], d, env, limit=300)
            if rc != 0:
                res.append("%s COMPILE-FAIL:\n%s" % (mode, out.strip()[-1500:])); break
            flags = ["-std=c99", "-ffp-contract=off"] + (["-O2"] if mode == "--no-rc" else ["-O1", "-DFMN_STATS", "-DFMN_NO_POOL"] + SAN)
            exe = os.path.join(d, "x" + mode)
            steps = [
                [CC] + flags + ["-w", "-c", os.path.join(d, "x.c"), "-o", exe + ".o"],
                [CC] + flags + ["-Wall", "-Wextra", "-Werror", "-I", RT, "-c", FIXTURE, "-o", exe + ".fx.o"],
                [CC] + (SAN if mode == "--rc" else []) + [exe + ".o", exe + ".fx.o", "-o", exe, "-lm"],
            ]
            failed = None
            for s in steps:
                b = subprocess.run(s, capture_output=True, text=True)
                if b.returncode != 0: failed = b.stderr[-800:]; break
            if failed: res.append("%s CC-FAIL %s" % (mode, failed)); continue
            renv = dict(os.environ, ASAN_OPTIONS="detect_leaks=0") if want_exit != 0 else None
            if spec.get("env"): renv = dict(renv or os.environ, **spec["env"])     # IO-c: e.g. FMN_TIME
            # FFI-b: --no-rc never frees (an update copies): cap its address space so a runaway case fails, not the machine
            cap = (lambda: resource.setrlimit(resource.RLIMIT_AS, (4 << 30, 4 << 30))) if mode == "--no-rc" else None
            if "stall" in spec:     # FFI-hold: the control: the program never finishes (killed after "stall" seconds, no output)
                try:
                    subprocess.run([exe], capture_output=True, text=True, timeout=spec["stall"], env=renv, preexec_fn=cap)
                    res.append("%s STALL-EXPECTED but the program finished" % mode)
                except subprocess.TimeoutExpired as e:
                    res.append("%s stalled ok" % mode if not e.stdout else "%s stalled with output %r" % (mode, e.stdout))
                continue
            r = subprocess.run([exe], capture_output=True, text=True, timeout=120, env=renv, preexec_fn=cap)
            bad = []
            if r.returncode != want_exit: bad.append("exit %d (expected %d)" % (r.returncode, want_exit))
            if r.stdout != exp: bad.append("OUTPUT DIFFERS")
            if "stderr" in spec and spec["stderr"] not in r.stderr: bad.append("stderr lacks %r" % spec["stderr"])
            if mode == "--rc" and want_exit == 0 and " live 0 " not in r.stderr: bad.append("live objects: " + r.stderr.strip()[-200:])
            if mode == "--rc" and "rc_stderr" in spec and spec["rc_stderr"] not in r.stderr: bad.append("stderr lacks %r" % spec["rc_stderr"])
            if "runtime error" in r.stderr or "AddressSanitizer" in r.stderr: bad.append("sanitizer report")
            if bad or verbose:
                res.append("%s %s\n--- got\n%s--- stderr\n%s" % (mode, ", ".join(bad) or "ran", r.stdout, r.stderr[-800:]) + ("--- expected\n" + exp if bad else ""))
            else:
                res.append("%s ok" % mode)
        if spec.get("tsan") and TSAN: res += tsan_run(d, exp, spec, want_exit)
        if WASM: res += wasm_runs(d, main, elm, env, exp, spec, want_exit)
        return res
    finally:
        if not os.environ.get("KEEP"): shutil.rmtree(work, ignore_errors=True)
        else: print("kept", work)


# FFI-e2: the host thread cases again under ThreadSanitizer (the counted C of the --rc leg, x.c, which is the last one built). The
# compiler is the first that links a TSan program: $TSAN_CC, gcc, clang, then clang with the runtime of an installed older clang
# (a system clang whose own compiler-rt lacks TSan); none: the legs are off (said in the header)
TSAN = None


def tsan_cc():
    import glob, shlex
    cands = ([shlex.split(os.environ["TSAN_CC"])] if os.environ.get("TSAN_CC") else []) + [["gcc"], ["clang"]]
    cands += [[cc, "-resource-dir", d] for cc in ("clang", "/usr/bin/clang") for d in sorted(glob.glob("/usr/lib/clang/*"), reverse=True)]
    with tempfile.TemporaryDirectory() as t:
        src = os.path.join(t, "t.c"); open(src, "w").write("int main(void) { return 0; }\n")
        for c in cands:
            try:
                b = subprocess.run(c + ["-fsanitize=thread", src, "-o", os.path.join(t, "t")], capture_output=True, text=True)
                if b.returncode == 0 and subprocess.run([os.path.join(t, "t")], capture_output=True).returncode == 0: return c
            except OSError:
                pass
    return None


def tsan_run(d, exp, spec, want_exit):
    flags = ["-std=c99", "-ffp-contract=off", "-O1", "-g", "-fsanitize=thread", "-DFMN_STATS", "-DFMN_NO_POOL"]
    exe = os.path.join(d, "x-tsan")
    for s in (TSAN + flags + ["-w", "-c", os.path.join(d, "x.c"), "-o", exe + ".o"],
              TSAN + flags + ["-w", "-I", RT, "-c", FIXTURE, "-o", exe + ".fx.o"],     # the gcc legs check its warnings
              TSAN + ["-fsanitize=thread", exe + ".o", exe + ".fx.o", "-o", exe, "-lm"]):
        b = subprocess.run(s, capture_output=True, text=True)
        if b.returncode != 0: return ["tsan CC-FAIL %s" % b.stderr[-800:]]
    r = subprocess.run([exe], capture_output=True, text=True, timeout=300, env=dict(os.environ, TSAN_OPTIONS="halt_on_error=1", **spec.get("env", {})))
    bad = []
    if r.returncode != want_exit: bad.append("exit %d (expected %d)" % (r.returncode, want_exit))
    if r.stdout != exp: bad.append("OUTPUT DIFFERS")
    if "ThreadSanitizer" in r.stderr: bad.append("tsan report")
    if want_exit == 0 and " live 0 " not in r.stderr: bad.append("live objects")
    if "rc_stderr" in spec and spec["rc_stderr"] not in r.stderr: bad.append("stderr lacks %r" % spec["rc_stderr"])
    return ["tsan %s\n--- got\n%s--- stderr\n%s" % (", ".join(bad), r.stdout[-600:], r.stderr[-1500:])] if bad else ["tsan ok"]


# FFI-b: every run case also built with make --target=wasm (the fixture compiled into the module through the "c-ffi" settings of
# the manifest, as a user's shims are) and run under wasmtime: stdout, exit code and stderr as natively (the live count is native only)
WASM = bool(os.environ.get("WASI_SDK_PATH")) and shutil.which(os.environ.get("WASMTIME", "wasmtime")) is not None


def wasm_runs(d, main, elm, env, exp, spec, want_exit):
    os.makedirs(os.path.join(d, "c"), exist_ok=True)
    shutil.copy(FIXTURE, os.path.join(d, "c", "fixture.c"))
    ej = json.load(open(os.path.join(d, "elm.json")))
    ej["firmiana"] = {"c-ffi": {"sources": ["c/fixture.c"], "include-dirs": [os.path.abspath(RT)]}}
    json.dump(ej, open(os.path.join(d, "elm.json"), "w"))
    res = []
    if spec.get("wasm") == "reject":     # FFI-e2: an asynchronous extern task is refused on WASM
        rc, out = attach.run([elm, "make", main, "--target=wasm", "--output=xw.wasm"], d, env, limit=300)
        ok = rc != 0 and "EXTERN TASK ASYNC ON WASM" in out
        return ["wasm reject ok" if ok else "wasm reject EXPECTED (rc %d):\n%s" % (rc, out.strip()[-1200:])]
    for mode in ("--no-rc", "--rc"):
        rc, out = attach.run([elm, "make", main, "--target=wasm", "--output=xw.wasm", mode], d, env, limit=300)
        if rc != 0: res.append("wasm %s COMPILE-FAIL:\n%s" % (mode, out.strip()[-1500:])); continue
        r = subprocess.run([os.environ.get("WASMTIME", "wasmtime"), "run", "xw.wasm"], cwd=d, capture_output=True, text=True, timeout=300)
        bad = []
        if r.returncode != want_exit: bad.append("exit %d (expected %d)" % (r.returncode, want_exit))
        if r.stdout != exp: bad.append("OUTPUT DIFFERS")
        if "stderr" in spec and spec["stderr"] not in r.stderr: bad.append("stderr lacks %r" % spec["stderr"])
        res.append("wasm %s %s" % (mode, ", ".join(bad) + "\n--- got\n" + r.stdout[-600:] + "--- stderr\n" + r.stderr[-600:] if bad else "ok"))
    return res


# FFI-b review: runtime/fmn_ffi.h and runtime/fmn_ports_api.h share `enum fmn_el` under one guard, so a shim may include them in
# either order (the fixture includes fmn_ffi.h first; this case compiles both orders, C99, warnings as errors)
HEADER_ORDER = "ffib-header-order"


def header_order():
    res = []
    with tempfile.TemporaryDirectory() as d:
        for first, second in (("fmn_ports_api.h", "fmn_ffi.h"), ("fmn_ffi.h", "fmn_ports_api.h")):
            src = os.path.join(d, "order.c")
            with open(src, "w") as f:
                f.write('#include "%s"\n#include "%s"\n' % (first, second)
                        + "int use(void) { void *p; return fmn_ffi_vector_alloc(FMN_EL_U8, 0, &p) != 0"
                        + " && fmn_hv_vector_alloc(FMN_EL_F64, 0, &p) != 0; }\n")
            r = subprocess.run([CC, "-std=c99", "-pedantic", "-Wall", "-Wextra", "-Werror", "-I", RT, "-c", src, "-o",
                                os.path.join(d, "order.o")], capture_output=True, text=True)
            res.append("%s then %s: %s" % (first, second, "ok" if r.returncode == 0 else "FAILED\n" + r.stderr.strip()))
    return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", default=os.path.join(ROOT, "bin", "elmficFA1")); ap.add_argument("--only"); ap.add_argument("-v", action="store_true")
    ap.add_argument("-j", type=int, default=4, help="parallel cases (at most 4 with --rc builds)")
    ap.add_argument("--no-wasm", action="store_true", help="FFI-b: leave out the --target=wasm runs")
    ap.add_argument("--no-tsan", action="store_true", help="FFI-e2: leave out the ThreadSanitizer runs")
    ap.add_argument("--raw-log", help="R2 #9: the file for the raw outputs of an elm-same case without a report (default $FFI_RAW_LOG, "
                    "else ffi-elm-same-raw.log in the temporary directory)")
    a = ap.parse_args()
    global RAW_LOG
    if a.raw_log: RAW_LOG = os.path.abspath(a.raw_log)
    global WASM
    if a.no_wasm: WASM = False
    global TSAN
    TSAN = None if a.no_tsan else tsan_cc()
    print("tsan runs: %s" % ("on (%s)" % " ".join(TSAN) if TSAN else "off (no compiler links -fsanitize=thread, or --no-tsan)"))
    print("wasm runs: %s" % ("on (wasmtime)" if WASM else "off (WASI_SDK_PATH or wasmtime missing, or --no-wasm)"))
    ids = a.only.split(",") if a.only else sorted(os.listdir(os.path.join(HERE, "cases"))) + list(manifest.CASES) + inc.CASES + check.CASES + [HEADER_ORDER]
    elm = os.path.abspath(a.elm)
    with ThreadPoolExecutor(max_workers=max(1, min(a.j, 4))) as ex:
        results = list(ex.map(lambda c: (c, header_order() if c == HEADER_ORDER else one(c, elm, a.v)), ids))
    bad = []
    for cid, res in results:
        print("==", cid)
        for line in res: print("  " + line.replace("\n", "\n  "))
        if not res or not all(l.endswith(" ok") for l in res): bad.append(cid)
    print("ffi: %d cases, %d failed%s" % (len(ids), len(bad), (": " + ", ".join(bad)) if bad else ""))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
