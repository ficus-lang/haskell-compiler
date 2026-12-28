#!/usr/bin/env python3
"""GUI-R5: the native page's shim (runtime/fmn_wasm_shim.js + fmn_transport_ipc.js + fmn_wasm_dom.js, as WasmReactor.nativeShimText
composes it) against the WASM page's, on the browser programs of firmiana-tests/dom/browser.

Each case is built once as a reactor (make --output=out/x.mjs). out/ipc.mjs is x.mjs with the WASM transport's text replaced by the
IPC transport's (the order of nativeShimText). firmiana-tools/dom/drive.mjs runs x.mjs (mode wasm) and ipc.mjs (mode ipc: the program is
the same x.wasm behind firmiana-tools/dom/ipc_host.mjs, a stand-in for the GUI host speaking the transport's items), with the case's
script: the outputs (body after every frame, ports, events) and the event traces (FMN_EVENT_TRACE, the calls a native replay reads)
must be equal. The dom step already checks the WASM run against Elm's.

R5b: the IPC page also runs on ipc_host's asynchronous host (posted items and batches on later macrotasks), with firmianaChannel.call
(mode ipcasync: must equal the WASM run too) and without it (mode ipcpost, the host before R5b: reported as "without call()
differs" where the update's items follow the listener, the gui-host XFAILs BEDecode, BETiming, BGAnim).

Not covered here: the real host's threads, the -4 park (ipc_host answers dom_more synchronously), Vector attachments
(GUI-d4), WASM-yield's holding (ipc_host has none: the cases with FMN_WASM_YIELD_STEPS are skipped).

GUI-R4f/R4g: firmiana-tests/guir5/order.py (hostrx/order: GuiLong, RxDue, GuiPorts, RxTiming against Elm's run; --only order).
GUI-R5c: firmiana-tests/guir5/r5c.py (elm/file's handle drop after firmianaChannel.settled(); --only R5c for those alone).
GUI-R4f2: firmiana-tests/guir5/ipc_yield.py (the IPC page answers the host's "y" with call(["cont"]); --only ipcyield); order.py
  also runs RxTiming (the listener's return, drive.mjs's "event" record, against the port outputs).
  python3 firmiana-tests/guir5/run.py --elm BIN [--elm-home DIR] [-j N] [--only A,B]
"""
import argparse, concurrent.futures, json, os, shutil, subprocess, sys, tempfile
import shimtext

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
WS = os.path.dirname(REPO)
BROWSER = os.path.join(REPO, "firmiana-tests", "dom", "browser")
DRIVE = os.path.join(REPO, "firmiana-tools", "dom", "drive.mjs")
RUNTIME = os.path.join(REPO, "runtime")
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
# compiled test programs run with a memory cap (systemd-run --user --scope, when there is one)
CAP = [CAPPED, "--user", "--scope", "--quiet", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]


def sh(cmd, cwd, env=None, timeout=300):
    try:
        p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, timeout=timeout)
        return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"


def read(p):
    with open(p, encoding="utf-8") as f: return f.read()


def cases():
    return sorted(f[:-4] for f in os.listdir(os.path.join(BROWSER, "src")) if f.startswith("B") and f.endswith(".elm"))


def run_case(name, elm, home, work):
    d = os.path.join(work, name)
    shutil.copytree(BROWSER, d, ignore=shutil.ignore_patterns("elm-stuff"))
    script = os.path.join(BROWSER, "src", name + ".json")
    if not os.path.exists(script):
        script = os.path.join(d, "script.json")
        with open(script, "w") as f: f.write('{"until": 2000}\n')
    sj = json.loads(read(script))
    if "FMN_WASM_YIELD_STEPS" in sj.get("env", {}):
        return True, "skip %s (WASM-yield holding: the program thread's)" % name
    rc, out, err = sh([elm, "make", "src/%s.elm" % name, "--output=out/x.mjs"], d, dict(os.environ, ELM_HOME=home))
    if rc != 0:
        return False, "FAIL %s: make failed\n%s" % (name, (out + err)[-600:])
    mjs = read(os.path.join(d, "out", "x.mjs"))
    wasm_t = read(os.path.join(RUNTIME, "fmn_transport_wasm.js")).replace("__FMN_WASM_FILE__", "x.wasm")
    ipc = shimtext.swap(mjs, wasm_t, read(os.path.join(RUNTIME, "fmn_transport_ipc.js")))
    if ipc is None:
        return False, "FAIL %s: x.mjs does not hold the WASM transport's text once" % name
    with open(os.path.join(d, "out", "ipc.mjs"), "w", encoding="utf-8") as f:
        f.write(ipc)
    node = CAP + ["node", "--max-old-space-size=2048", DRIVE]
    res = {}
    for mode, mod in (("wasm", "out/x.mjs"), ("ipc", "out/ipc.mjs"), ("ipcasync", "out/ipc.mjs"), ("ipcpost", "out/ipc.mjs")):
        trace = os.path.join(d, "events-%s.txt" % mode)
        rc, out, err = sh(node + [mode, mod, "out/x.wasm", script], d, dict(os.environ, FMN_EVENT_TRACE=trace))
        if rc != 0 or out.strip() == "":
            return False, "FAIL %s: %s run: exit %d\n%s" % (name, mode, rc, err[-800:])
        res[mode] = (out, read(trace) if os.path.exists(trace) else "", err)
    bad = []
    for m in ("ipc", "ipcasync"):
        if res[m][0] != res["wasm"][0]:
            bad.append("OUTPUT DIFFERS\n--- wasm\n%s--- %s\n%s" % (res["wasm"][0][:1500], m, res[m][0][:1500]))
        if res[m][1] != res["wasm"][1]:
            bad.append("TRACE DIFFERS\n--- wasm\n%s--- %s\n%s" % (res["wasm"][1][:1500], m, res[m][1][:1500]))
        if res[m][2] != res["wasm"][2]:
            bad.append("STDERR DIFFERS\n--- wasm\n%s--- %s\n%s" % (res["wasm"][2][-800:], m, res[m][2][-800:]))
    if bad:
        return False, "FAIL %s: %s" % (name, "\n".join(bad))
    post = "" if res["ipcpost"][:2] == res["wasm"][:2] else ", without call() differs"
    return True, "ok %s (%d trace lines%s)" % (name, res["ipc"][1].count("\n"), post)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", default=os.path.join(WS, "elm-home-difftest", "0.19.3"))
    ap.add_argument("-j", type=int, default=2)
    ap.add_argument("--only")
    a = ap.parse_args()
    if not os.environ.get("WASI_SDK_PATH"):
        print("guir5: SKIP (WASI_SDK_PATH is not set)")
        return 0
    elm = os.path.abspath(a.elm)
    names = cases()
    if a.only: names = [n for n in names if n in a.only.split(",")]
    work = tempfile.mkdtemp(prefix="guir5.", dir=os.environ.get("TMPDIR"))
    try:
        homes = []
        for i in range(max(1, a.j)):        # the compiler locks ELM_HOME: one copy per worker
            h = os.path.join(work, "home%d" % i)
            os.makedirs(h)
            subprocess.run(["cp", "-r", "--reflink=auto", a.elm_home, h], check=True)
            homes.append(os.path.join(h, os.path.basename(a.elm_home.rstrip("/"))))
        import threading
        lock, free = threading.Lock(), list(homes)

        def one(n):
            with lock: h = free.pop()
            try: return run_case(n, elm, h, work)
            finally:
                with lock: free.append(h)

        failed = ran = 0
        with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, a.j)) as ex:
            for ok, line in ex.map(one, names):
                print(line, flush=True)
                failed += 0 if ok else 1
                ran += 0 if line.startswith("skip") else 1
        # GUI-R4f, GUI-R4g: order and timing against Elm's (firmiana-tests/guir5/order.py; --only order for those alone)
        if not a.only or "order" in a.only.split(","):
            sys.path.insert(0, HERE)
            import order
            for ok, line in order.run_cases(elm, homes[0], work, REPO, sh, CAP):
                print(line, flush=True)
                failed += 0 if ok else 1
                ran += 1
        # GUI-R5c: elm/file's handle drop after firmianaChannel.settled() (firmiana-tests/guir5/r5c.py)
        if not a.only or "R5c" in a.only.split(","):
            sys.path.insert(0, HERE)
            import r5c
            for ok, line in r5c.run_cases(elm, homes[0], work, REPO, sh, CAP):
                print(line, flush=True)
                failed += 0 if ok else 1
                ran += 1
        # GUI-R4f2: the IPC page answers the host's "y" with call(["cont"]) (firmiana-tests/guir5/ipc_yield.py; --only ipcyield)
        if not a.only or "ipcyield" in a.only.split(","):
            sys.path.insert(0, HERE)
            import ipc_yield
            for ok, line in ipc_yield.run_cases(REPO, sh):
                print(line, flush=True)
                failed += 0 if ok else 1
                ran += 1
        print("guir5: %d cases, %d failed" % (ran, failed))
        return 1 if failed else 0
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
