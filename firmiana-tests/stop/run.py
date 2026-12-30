#!/usr/bin/env python3
"""STOP-1 (docs/notes/STOP-1.md): a program that reaches a limit ends with one message on stderr and exit code 1, after what it had printed.

  run.py --elm COMPILER --elm-home DIR [--no-wasm] [--no-windows]

src/StopSt.fmn (one thread) and src/StopMt.fmn (four processes; workers) use up the memory, or the step budget of a regular expression: gcc, clang and
tcc, --rc and --no-rc, the counting and checking builds, ASan (its leak check must not change the code), wasmtime, a module of the pages' kind under
node, Windows under Wine (the budget only: Wine does not run in a small address space). Memory is limited by RLIMIT_AS, on wasm32 by the
module's maximum. No line of the journal may speak of a core of these programs. Part of the gate step allocsize. Two at a time."""
import argparse, json, os, resource, shutil, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__)); TESTS = os.path.dirname(HERE)
sys.dont_write_bytecode = True
sys.path.append(TESTS)
import nocore
RUNTIME = os.path.join(TESTS, "..", "runtime")
SAY = {"memory": "Firmiana: out of memory\n", "regex": "Firmiana: a regular expression exceeded its step budget\n"}
STD = ["-std=c99", "-ffp-contract=off", "-w", "-DFMN_STACK_MB=64"]
FULL = b"\x80\x80\x04"                            # 65536 pages of 64 KB, the maximum that fmn gives a module
SMALL = b"\x80\x84\x00"                           # 512 pages, 32 MB
ok = bad = 0


def check(name, good, why=""):
    global ok, bad
    ok += bool(good); bad += not good
    print("ok   " + name if good else "FAIL %s: %s" % (name, str(why)[-600:]), flush=True)


def sh(cmd, **k): return subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=100, **k)


def need(cmd, **k):
    r = sh(cmd, **k)
    if r.returncode: raise SystemExit("stop: FAIL %s\n%s" % (" ".join(cmd), (r.stdout + r.stderr)[-2000:]))


def limited(mb):
    def f():
        if mb: resource.setrlimit(resource.RLIMIT_AS, (mb << 20, mb << 20))
        nocore.limit()
    return f


def cap_module(path):
    """the module with a maximum memory of 32 MB: the bytes of the limit in its memory section"""
    b = open(path, "rb").read(); i = 8
    while i < len(b):
        kind, i, n, s = b[i], i + 1, 0, 0
        while True:
            n |= (b[i] & 127) << s; s += 7; i += 1
            if not b[i - 1] & 128: break
        if kind == 5:
            body = b[i:i + n]; assert body.endswith(FULL), body
            open(path, "wb").write(b[:i] + body[:-3] + SMALL + b[i + n:]); return
        i += n
    raise SystemExit("stop: FAIL no memory section in " + path)


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--no-wasm", action="store_true"); ap.add_argument("--no-windows", action="store_true"); a = ap.parse_args()
    elm = os.path.abspath(a.elm); since = time.strftime("%Y-%m-%d %H:%M:%S")
    tmp = tempfile.mkdtemp(prefix="stop-", dir=os.environ.get("TMPDIR") or os.environ.get("CLAUDE_CODE_TMPDIR"))
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home)); proj = os.path.join(tmp, "p")
    shutil.copytree(HERE, proj, ignore=shutil.ignore_patterns("elm-stuff", "__pycache__", "run.py"))
    def make(n, out, *flags): need([elm, "make", "src/%s.fmn" % n, "--output=" + out, *flags], cwd=proj, env=env)
    try:
        jobs = []                                 # name, compile command, [(mode, run command, environment, MB)]
        for n in ("StopSt", "StopMt"):
            make(n, n + ".c", "--rc")
        make("StopSt", "StopStN.c", "--no-rc")
        def native(n, tag, cc, modes, workers=None, mb=400, link=("-lm", "-lpthread")):
            exe = os.path.join(proj, "%s-%s" % (n, tag)); e = {} if workers is None else {"FMN_WORKERS": workers}
            jobs.append((cc + STD + ["-I", RUNTIME, n + ".c", "-o", exe, *link], [("%s %s %s%s" % (n, tag, m, "" if workers is None else " workers " + workers), m, [exe], e, mb) for m in modes]))
        both = ("memory", "regex")
        native("StopSt", "gcc", ["gcc", "-O2"], both); native("StopStN", "norc", ["gcc", "-O2"], both); native("StopSt", "clang", ["clang", "-O2"], both)
        if shutil.which("tcc"): native("StopSt", "tcc", ["tcc"], both)
        native("StopSt", "check", ["gcc", "-O1", "-DFMN_STATS", "-DFMN_CHECK"], both)
        native("StopSt", "dropall", ["gcc", "-O1", "-DFMN_DROP_ALL"], both, mb=1000)
        native("StopSt", "asan", ["gcc", "-O1", "-fsanitize=address", "-DFMN_NO_POOL"], ("regex",), mb=0)
        for w in ("0", "2"):
            native("StopMt", "gcc" + w, ["gcc", "-O2"], both, w, 1200)
            native("StopMt", "clang" + w, ["clang", "-O2", "-DFMN_STATS"], both, w, 1200)
        native("StopMt", "asan", ["gcc", "-O1", "-fsanitize=address", "-DFMN_NO_POOL"], ("regex",), "2", 0)
        mingw = os.path.join(os.environ.get("FIRMIANA_MINGW") or os.path.join(TESTS, "..", "..", "tools", "llvm-mingw-20261202"), "bin")
        mingw = os.path.join(os.path.realpath(mingw), "x86_64-w64-mingw32-clang")
        wine = {"WINEPREFIX": os.path.join(tmp, "wine"), "WINEDEBUG": "-all", "WINEDLLOVERRIDES": "mscoree,mshtml=;winedbg.exe=d"}
        windows = not a.no_windows and os.path.isfile(mingw) and shutil.which("wine")
        if not windows: print("stop: SKIP Windows (no Wine or llvm-mingw, or --no-windows)")
        for n in ("StopSt", "StopMt") if windows else ():
            exe = os.path.join(proj, n + ".exe")
            jobs.append(([mingw, "-O2"] + STD + ["-I", RUNTIME, n + ".c", "-o", exe, "-static", "-lpthread", "-lws2_32"], [("windows %s regex" % n, "regex", ["wine", exe], dict(wine, FMN_WORKERS="2"), 0)]))
        if not a.no_wasm:
            make("StopSt", "cmd.wasm", "--target=wasm"); make("StopSt", "page.mjs.d.mjs", "--target=wasm")
            cap_module(proj + "/page.mjs.d.wasm")
            wt = [os.environ.get("WASMTIME", "wasmtime"), "run", "-W", "max-memory-size=33554432"]
            jobs.append((None, [("wasm command " + m, m, wt + ["--env", "FMN_FLAGS=" + json.dumps(m), proj + "/cmd.wasm"], {}, 0) for m in both]
                             + [("wasm page " + m, m, ["node", proj + "/page.mjs", proj + "/page.mjs.d.mjs", proj + "/page.mjs.d.wasm", m], {}, 0) for m in both]))
        if windows: sh(["wineboot", "-i"], env=dict(os.environ, **wine))
        def go(job):
            if job[0]:
                r = sh(job[0], cwd=proj)
                if r.returncode: return [(" ".join(job[0]), None, "", r.stderr, "")]
            return [(name, *run(cmd, dict(os.environ, FMN_FLAGS=json.dumps(m), **e), mb), m) for name, m, cmd, e, mb in job[1]]
        def run(cmd, e, mb):
            r = sh(cmd, env=e, preexec_fn=limited(mb))
            if cmd[0] == "node" and r.returncode == 0: d = json.loads(r.stdout); return d["code"], d["out"], d["err"]
            return r.returncode, r.stdout, r.stderr
        with ThreadPoolExecutor(2) as ex:
            for rs in ex.map(go, jobs):
                for name, code, out, err, m in rs:
                    if m == "": check("build " + name, False, err); continue
                    good = code == 1 and out.replace("\r", "") == 'limit: "%s"\n' % m and err.replace("\r", "") == SAY[m]
                    check(name, good, "code %s, stdout %r, stderr %r" % (code, out[-200:], err[-400:]))
        if shutil.which("journalctl"):
            j = sh(["journalctl", "--since", since, "--no-pager", "-q", "-g", "core"]).stdout
            lines = [l for l in j.splitlines() if "Stop" in l]
            check("no core in the journal", not lines, "\n".join(lines[:3]))
    finally:
        if os.path.isdir(os.path.join(tmp, "wine")): subprocess.run(["wineserver", "-k"], env=dict(os.environ, WINEPREFIX=os.path.join(tmp, "wine")), capture_output=True)
        shutil.rmtree(tmp, ignore_errors=True)
    print("stop: %d ok, %d failures" % (ok, bad)); return bad != 0


sys.exit(main())
