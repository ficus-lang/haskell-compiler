#!/usr/bin/env python3
"""W2 (docs/WASM-DESIGN.md sections 1 and 2): the WASM reactor and its JavaScript shim against Elm's JS run.

Every effects-e2 and effects-e3 case that has an Elm golden (written by elm0193's JS run: expected/e2_*.out, expected/e3_*.out/.err/.code)
is built with `make --output=P.mjs` (P.wasm, the reactor, and P.mjs, the shim) and driven under node by wasmports/run_wasm.mjs, the
twin of effects3/ref/run3.js: the same flags, the same runner or host script, through the shim's `app.ports` in place of Elm's.
stdout (Debug.log and the port log, in order), stderr and the exit status must equal the golden (e2: stdout and exit 0).
The cases run with the environment of their table (FMN_TIME: the virtual clock, every deadline is 0 ms away); the `@real` cases run
timers on the real clock (one setTimeout per deadline). Covered: timers (Process.sleep, Time.every), flags (every E3b case), ports
both ways, re-entrant send from a subscriber (E3Reentry), crash 2 and crash 4 texts.
Skipped: e3 cases marked "hand" (C runner behaviour, no Elm run) and the C-only "api" mode.
WEB-misc: the webmisc cases (wm-*, webmisc/run.py goldens), the zone from the host's Intl through the shim's host_zone import.
W3: the typed array cases of w3/w3.py (w3/src/W3Vec.fmn through w3/run_w3.mjs, release and counted builds; --only w3).
Also the `@wasmtime` cases of command.py: WASI command builds of the programs whose scheduler and Concurrent objects keep references in
8 byte words (the wasm32 regressions of the generic release), under wasmtime against the elm0193 goldens (T1a: t1a/expected).
WEB-size2: host32.py, the size caps of the host value builders on wasm32 (a C host of effects3/src/E3Api.fmn, counted; --only host32).

  python3 firmiana-tests/wasmports/run.py --elm bin/elmficNN --elm-home H [--only a,b] [-j 4]       exit 1 on any failure
Needs WASI_SDK_PATH (wasi-sdk 34) and node."""
import argparse, importlib.util, os, shutil, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
FT = os.path.dirname(HERE)
DRIVER = os.path.join(HERE, "run_wasm.mjs")


def load(name):
    spec = importlib.util.spec_from_file_location(name, os.path.join(FT, name + ".py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


E2, E3 = load("effects_e2"), load("effects_e3")
_wm = importlib.util.spec_from_file_location("webmisc_run", os.path.join(FT, "webmisc", "run.py"))
WM = importlib.util.module_from_spec(_wm); _wm.loader.exec_module(WM)
spec = importlib.util.spec_from_file_location("wasmports_command", os.path.join(HERE, "command.py"))
CMD = importlib.util.module_from_spec(spec); spec.loader.exec_module(CMD)
spec = importlib.util.spec_from_file_location("wasmports_hostcases", os.path.join(HERE, "hostcases.py"))
HOST = importlib.util.module_from_spec(spec); spec.loader.exec_module(HOST)      # W2b: host bindings
spec = importlib.util.spec_from_file_location("wasmports_w3", os.path.join(HERE, "w3", "w3.py"))
W3 = importlib.util.module_from_spec(spec); spec.loader.exec_module(W3)
spec = importlib.util.spec_from_file_location("wasmports_host32", os.path.join(HERE, "host32.py"))
H32 = importlib.util.module_from_spec(spec); spec.loader.exec_module(H32)   # WEB-size2
REAL = ["E2Sleep", "E2Ports", "E2PortsIn", "E2Order"]     # also on the real clock


def cases(tmp):
    """(name, project, program, environment, (out, err, code) or (out, filter) for e2)"""
    out = []
    for n, (env, _copies, filt, _) in E2.TESTS.items():
        e = E2.envOf(env)
        want = open(os.path.join(FT, "expected", "e2_%s.out" % n.lower())).read()
        out.append(("e2-" + n, "effects2", n, e, ("e2", want, filt)))
        if n in REAL:
            out.append(("e2-%s@real" % n, "effects2", n, {k: v for k, v in e.items() if k != "FMN_TIME"}, ("e2", want, filt)))
    for n, (prog, mode, env, kind, _) in E3.TESTS.items():
        if kind == "hand" or mode == "api":
            continue
        out.append(("e3-" + n, "effects3", prog, E3.envOf(env, tmp), ("e3",) + E3.expected(n)))
    # WEB-misc: Url, getHostEndianness, and Time.here/getZoneName through the shim's host_zone (TZ of node)
    for n, (prog, env, _) in list(WM.TESTS.items()) + list(WM.WASM_ONLY.items()):
        out.append(("wm-" + n, "webmisc", prog, dict(env), ("e2", open(WM.golden_path(n)).read(), None)))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--only"); ap.add_argument("-j", type=int, default=4)
    a = ap.parse_args()
    if not os.environ.get("WASI_SDK_PATH"):
        print("wasm-ports: SKIP (WASI_SDK_PATH is not set)"); return 0
    tmp = tempfile.mkdtemp(dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    E3.gen(tmp)
    for p in ("effects2", "effects3", "webmisc"):
        shutil.copytree(os.path.join(FT, p), os.path.join(tmp, p), ignore=shutil.ignore_patterns("elm-stuff", "ref", "host"))
    CMD.copy_projects(tmp)
    sel = lambda c: not a.only or any(o in (c[0], c[2]) for o in a.only.split(","))
    todo = [c for c in cases(tmp) if sel(c)]
    ctodo = [c for c in CMD.cases(E2) if sel(c)]
    HOST.copy_project(tmp)
    htodo = [c for c in HOST.cases() if sel(c)]
    built, bad = {}, 0

    def report(ok, what, detail=""):
        nonlocal bad
        print(("ok   " if ok else "FAIL ") + what + ("" if ok else "  " + detail)); bad += 0 if ok else 1

    for _, proj, prog, _, _ in todo:                      # one compile at a time
        key = (proj, prog)
        if key in built: continue
        mjs = os.path.join(tmp, "out", proj, prog + ".mjs")
        p = subprocess.run([os.path.abspath(a.elm), "make", "src/%s.fmn" % prog, "--output=" + mjs], cwd=os.path.join(tmp, proj),
                           env=dict(os.environ, ELM_HOME=a.elm_home), capture_output=True)
        built[key] = mjs if p.returncode == 0 and os.path.exists(mjs) and os.path.exists(mjs[:-4] + ".wasm") else None
        if built[key] is None: report(False, "%s/%s compiles to a reactor" % (proj, prog), (p.stdout + p.stderr).decode()[-400:])

    cbuilt = {}
    for c in ctodo:                                       # the WASI commands, one compile at a time
        cbuilt[c[0]], msg = CMD.build(a.elm, a.elm_home, tmp, c[1], c[2])
        if cbuilt[c[0]] is None: report(False, "%s/%s compiles to a WASI command" % (c[1], c[2]), msg)
    hbuilt = None
    if htodo:                                             # W2b: the host binding program, as a reactor and its counted build
        hbuilt, msg = HOST.build(a.elm, a.elm_home, tmp)
        if hbuilt is None: report(False, "host/W2bHost compiles to a reactor and a counted reactor", msg)

    def one(c):
        name, proj, prog, env, want = c
        mjs = built[(proj, prog)]
        if mjs is None: return (False, name, "not built")
        base = {k: v for k, v in os.environ.items() if not k.startswith("FMN_")}
        try:
            r = subprocess.run(["node", DRIVER, mjs], env=dict(base, **env), capture_output=True, timeout=300)
        except subprocess.TimeoutExpired:
            return (False, name, "timeout")
        out, err = r.stdout.decode(), r.stderr.decode()
        if want[0] == "e2":
            _, wout, filt = want
            got = filt(out) if filt else out
            ok = r.returncode == 0 and got == (filt(wout) if filt else wout)
            return (ok, name + ": port log = elm0193", "exit %d\n--- got\n%s\n--- want\n%s\n--- stderr\n%s" % (r.returncode, got[-500:], wout[-500:], err[-400:]))
        _, wout, werr, wcode = want
        ok = out == wout and err == werr and r.returncode == wcode
        return (ok, name + ": stdout, stderr, exit = elm0193",
                "exit %d (want %d)\n--- got\n%s\n--- want\n%s\n--- stderr\n%s\n--- want stderr\n%s" % (r.returncode, wcode, out[-500:], wout[-500:], err[-400:], werr[-400:]))

    w3res = []
    if not a.only or "w3" in a.only.split(","):             # W3: typed arrays (w3/w3.py)
        w3built, msg = W3.build(a.elm, a.elm_home, tmp)
        w3res = W3.run(w3built) if w3built else [(False, "w3/W3Vec compiles to a reactor (and a counted reactor)", msg)]

    h32res = []
    if not a.only or "host32" in a.only.split(","):         # WEB-size2: the host value builders' size caps (host32.py)
        wasm, msg = H32.build(a.elm, a.elm_home, tmp)
        h32res = [H32.run_case(wasm)] if wasm else [(False, H32.NAME + " builds", msg)]

    with ThreadPoolExecutor(max_workers=max(1, min(a.j, 4))) as ex:
        for ok, what, detail in ex.map(one, todo):
            report(ok, what, detail)
        for ok, what, detail in ex.map(lambda c: CMD.run_case(c, cbuilt[c[0]]) if cbuilt[c[0]] else (False, c[0], "not built"), ctodo):
            report(ok, what, detail)
        for ok, what, detail in ex.map(lambda c: HOST.run_case(c, hbuilt) if hbuilt else (False, c[0], "not built"), htodo):
            report(ok, what, detail)
    for ok, what, detail in w3res + h32res:
        report(ok, what, detail)
    shutil.rmtree(tmp, ignore_errors=True)
    print("wasm-ports: %d cases, %d failed" % (len(todo) + len(ctodo) + len(htodo) + len(w3res) + len(h32res), bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
