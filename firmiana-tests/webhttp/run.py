#!/usr/bin/env python3
"""WEB-http (docs/WEB-KERNELS-AUDIT.md section 2): elm/http on the WASM reactor against Elm 0.19.3.

Each case is a Platform.worker of firmiana-tests/webhttp/project (src/H*.elm, the shared port module src/Common.elm) that makes requests
to a local test server (server.mjs: fixed bodies, status codes, a redirect, delays for Timeout, a large body in pieces for progress,
an echo of what it received, and a port that refuses connections for NetworkError) and prints each result on its port. It is built
by bin/elm0193 (JavaScript) and by the compiler under test (`make src/X.fmn --output=x.mjs`: the reactor), and both run under node
with jsdom's XMLHttpRequest (drive.mjs); the traces must be equal. Plus:
  - fallback: HGet, HErrors and HStatus again with no XMLHttpRequest (the shim's fetch), against the same Elm trace;
  - yield: HGet, HTrack and HCancel again with a budget of 2 steps a drain (FMN_WASM_YIELD_STEPS=2: answers and progress events
    arrive while work is queued and are held, runtime/fmn_wasm_yield.h), against the same Elm trace;
  - command: a WASM command (--output=X.wasm) of an Http program, run by wasmtime and node:wasi, exits 1 with "Http needs the browser
    host; run the generated index.html", no trap;
  - native: a native executable and C output of an Http program are refused at compile time ("HTTP WITHOUT A BROWSER");
  - jsid: the compiler's JavaScript for an Http program (`make src/HGet.elm --output=x.js`) is byte identical to elm0193's, or
    differs only as listed in firmiana-tests/jsid-expect.txt (webhttp/HGet).
Prints `webhttp: N cases, F failed`. Needs WASI_SDK_PATH and firmiana-tools/dom/node_modules (jsdom)."""
import argparse, concurrent.futures, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
WS = os.path.dirname(REPO)
PROJECT = os.path.join(HERE, "project")
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(HERE, ".."))
import jsid_diff      # noqa: E402
CASES = ["HGet", "HStatus", "HErrors", "HPost", "HBytes", "HTask", "HTrack", "HCancel"]
FALLBACK = ["HGet", "HErrors", "HStatus"]
YIELD = ["HGet", "HTrack", "HCancel"]
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "--quiet", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]


def sh(cmd, cwd, env=None, timeout=900):
    try:
        p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"


def project(d, fmn):
    shutil.copytree(PROJECT, d, ignore=shutil.ignore_patterns("elm-stuff"))
    if fmn:
        for f in os.listdir(os.path.join(d, "src")):
            os.rename(os.path.join(d, "src", f), os.path.join(d, "src", f[:-4] + ".fmn"))
    return d


def drive(mode, js, name, flags, cwd, env=None):
    return sh(CAP + ["node", "--max-old-space-size=2048", os.path.join(HERE, "drive.mjs"), mode, js, name, flags], cwd, env, timeout=60)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", required=True)
    ap.add_argument("-j", type=int, default=2)
    ap.add_argument("--only", default="")
    ap.add_argument("--keep", action="store_true")
    a = ap.parse_args()
    elm = os.path.abspath(a.elm)
    only = [c for c in a.only.split(",") if c]
    cases = [c for c in CASES if not only or c in only]
    work = tempfile.mkdtemp(prefix="webhttp.")
    env = dict(os.environ, ELM_HOME=a.elm_home, FIRMIANA_HOME=a.elm_home)
    server = subprocess.Popen(["node", os.path.join(HERE, "server.mjs")], stdout=subprocess.PIPE, text=True)
    failed, n = [], 0
    try:
        port, refused = server.stdout.readline().split()
        flags = "http://127.0.0.1:%s http://127.0.0.1:%s/refused" % (port, refused)
        # Elm: one build of every case
        de = project(os.path.join(work, "elm"), False)
        rc, out, err = sh([os.path.join(WS, "bin", "elm0193"), "make"] + ["src/%s.elm" % c for c in cases] + ["--output=elm.js"], de, env)
        if rc != 0:
            print("FAIL elm0193 build\n" + (out + err)[-1500:])
            print("webhttp: 0 cases, 1 failed")
            return 1

        def one(name):
            d = project(os.path.join(work, name), True)
            rc, out, err = sh([elm, "make", "src/%s.fmn" % name, "--output=%s.mjs" % name.lower()], d, env)
            if rc != 0: return [(name, False, "build failed\n" + (out + err)[-1500:])]
            res = []
            rc, exp, err = drive("elm", os.path.join(de, "elm.js"), name, flags, de)
            if rc != 0: return [(name, False, "Elm run failed (%d)\n%s" % (rc, (exp + err)[-800:]))]
            rc, got, err = drive("wasm", "%s.mjs" % name.lower(), name, flags, d)
            ok = rc == 0 and got == exp
            res.append((name, ok, "" if ok else "status %d\n--- elm\n%s--- fmn\n%s%s" % (rc, exp, got, err[-800:])))
            if name in FALLBACK:
                rc, got, err = drive("wasm", "%s.mjs" % name.lower(), name, flags, d, dict(os.environ, FMN_HTTP_NO_XHR="1"))
                ok = rc == 0 and got == exp
                res.append((name + " fallback", ok, "" if ok else "status %d\n--- elm\n%s--- fmn (fetch)\n%s%s" % (rc, exp, got, err[-800:])))
            if name in YIELD:
                rc, got, err = drive("wasm", "%s.mjs" % name.lower(), name, flags, d, dict(os.environ, FMN_WASM_YIELD_STEPS="2"))
                ok = rc == 0 and got == exp
                res.append((name + " yield", ok, "" if ok else "status %d\n--- elm\n%s--- fmn (2 steps a drain)\n%s%s" % (rc, exp, got, err[-800:])))
            if name == "HGet":
                for out_name in ("hget", "hget.c"):
                    rc, out, err = sh([elm, "make", "src/HGet.fmn", "--output=" + out_name], d, env)
                    ok = rc != 0 and "HTTP WITHOUT A BROWSER" in out + err and not os.path.exists(os.path.join(d, out_name))
                    res.append(("HGet native " + out_name, ok, "" if ok else "status %d\n%s" % (rc, (out + err)[-800:])))
            if name == "HGet" and os.environ.get("WASI_SDK_PATH"):   # HCmd = the audit's P03 (Browser.element, Http.get)
                # FIX-dist: a WASM command (--output=X.wasm) has no browser host: a clear message and exit 1, not a trap
                rc, out, err = sh([elm, "make", "src/HCmd.fmn", "--output=hcmd.wasm"], d, env)
                if rc != 0: res.append(("HCmd command build", False, "build failed\n" + (out + err)[-800:]))
                else:
                    runs = [("wasmtime", ["wasmtime", "run", "hcmd.wasm"])] if shutil.which("wasmtime") else []
                    runs.append(("node:wasi", ["node", "--no-warnings", "-e", "const {WASI}=require('node:wasi');const w=new WASI({version:'preview1',returnOnExit:true});"
                                 "WebAssembly.instantiate(require('fs').readFileSync('hcmd.wasm'),w.getImportObject()).then(r=>process.exit(w.start(r.instance)))"]))
                    for tag, cmd in runs:
                        rc, o, e = sh(cmd, d, env, timeout=60)
                        ok = rc == 1 and "Http needs the browser host; run the generated index.html" in e and "trap" not in e and "unreachable" not in e + o
                        res.append(("HCmd command " + tag, ok, "" if ok else "status %d\n%s%s" % (rc, o[-400:], e[-800:])))
            return res

        with concurrent.futures.ThreadPoolExecutor(max_workers=a.j) as ex:
            for res in ex.map(one, cases):
                for name, ok, why in res:
                    n += 1
                    print(("ok   " if ok else "FAIL ") + name + ("" if ok else ": " + why))
                    if not ok: failed.append(name)
        # the JavaScript of an Http program is Elm's
        if not only or "jsid" in only:
            dj = project(os.path.join(work, "jsid"), False)
            rc1, o1, e1 = sh([os.path.join(WS, "bin", "elm0193"), "make", "src/HGet.elm", "--output=a.js"], dj, env)
            rc2, o2, e2 = sh([elm, "make", "src/HGet.elm", "--output=b.js"], dj, env)
            theirs, ours = os.path.join(dj, "a.js"), os.path.join(dj, "b.js")
            same = rc1 == 0 and rc2 == 0 and (open(theirs, "rb").read() == open(ours, "rb").read()
                                              or bool(jsid_diff.reason("webhttp/HGet", "dev", theirs, ours)))
            n += 1
            print(("ok   " if same else "FAIL ") + "jsid HGet" + ("" if same else ": %d %d\n%s" % (rc1, rc2, (o1 + e1 + o2 + e2)[-800:])))
            if not same: failed.append("jsid")
        if server.poll() is not None:
            n += 1
            print("FAIL server: the test server ended (status %s) before the last case" % server.returncode)
            failed.append("server")
    finally:
        server.terminate()
        if a.keep: print("kept: " + work)
        else: shutil.rmtree(work, ignore_errors=True)
    print("webhttp: %d cases, %d failed" % (n, len(failed)))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
