"""GUI-R4f and GUI-R4g (GUI planner rev 575): the page side of firmiana-tests/hostrx/order_cases.py. The programs of
firmiana-tests/hostrx/order (GuiLong and GuiPorts from gui-host e822f85, RxDue, RxTiming (GUI-R4f2: with the times the listeners
return); NAME.json is firmiana-tools/dom/drive.mjs's script) as the
WASM page (mode wasm) and the IPC page behind firmiana-tools/dom/ipc_host.mjs (modes ipc and ipcasync: ipc_host asynchronous with
firmianaChannel.call and, as the GUI host with R4g's fmn_rx_out_yield, a port value given to the page at once with its subscriber's
sends run nested) must give Elm's timed port outputs (bin/elm0193's build under the same drive.mjs). RxDue's "light at 10" also
needs the WASM clock's exact nanoseconds (fmn_transport_wasm.js and ipc_host.mjs: Date.now() * 1e6 as a double read 9).
The control of a case with an echo subscriber, ipcasync with IPC_NO_OUTYIELD=1 (port values batched as before R4g), must differ."""
import json, os, shutil
import shimtext

CASES = ["GuiLong", "RxDue", "GuiPorts", "RxTiming"]


def run_cases(elm, home, work, repo, sh, cap):
    """[(ok, line)]"""
    src = os.path.join(repo, "firmiana-tests", "hostrx", "order")
    elm0193 = os.path.join(os.path.dirname(repo), "bin", "elm0193")
    runtime = os.path.join(repo, "runtime")
    drive = os.path.join(repo, "firmiana-tools", "dom", "drive.mjs")
    with open(os.path.join(runtime, "fmn_transport_wasm.js"), encoding="utf-8") as f:
        wasm_t = f.read().replace("__FMN_WASM_FILE__", "x.wasm")
    with open(os.path.join(runtime, "fmn_transport_ipc.js"), encoding="utf-8") as f:
        ipc_t = f.read()
    env = dict(os.environ, ELM_HOME=home) if home else dict(os.environ)
    node = cap + ["node", "--max-old-space-size=2048", drive]
    res = []
    for name in CASES:
        d = os.path.join(work, "order-" + name)
        shutil.copytree(src, d, ignore=shutil.ignore_patterns("elm-stuff"))
        with open(os.path.join(d, "src/%s.json" % name)) as f:
            js = json.load(f)
        script = "drive-%s.json" % name                 # GUI-R4f2: "event" in outs is drive.mjs's own record, not a port
        with open(os.path.join(d, script), "w") as f:
            json.dump(dict(js, outs=[o for o in js["outs"] if o != "event"]), f)

        def outs(out):
            return [[float(o[0]), o[1]] + ([] if o[1] == "event" else [o[2]]) for o in json.loads(out)["outs"] if o[1] in js["outs"]]
        rc, out, err = sh([elm0193, "make", "src/%s.elm" % name, "--output=elm.js"], d, env)
        if rc == 0:
            rc, out, err = sh(node + ["elm", "elm.js", name, script], d, env)
        if rc != 0 or not out.strip():
            res.append((False, "FAIL order %s: Elm's run: %s" % (name, (out + err)[-600:])))
            continue
        want = outs(out)
        rc, out, err = sh([elm, "make", "src/%s.elm" % name, "--output=out/x.mjs"], d, env)
        if rc != 0:
            res.append((False, "FAIL order %s: make failed\n%s" % (name, (out + err)[-600:])))
            continue
        with open(os.path.join(d, "out", "x.mjs"), encoding="utf-8") as f:
            mjs = f.read()
        ipc = shimtext.swap(mjs, wasm_t, ipc_t)
        if ipc is None:
            res.append((False, "FAIL order %s: x.mjs does not hold the WASM transport's text once (a binary older than runtime/?)" % name))
            continue
        with open(os.path.join(d, "out", "ipc.mjs"), "w", encoding="utf-8") as f:
            f.write(ipc)
        bad, got = [], {}
        runs = [("wasm", "out/x.mjs", {}), ("ipc", "out/ipc.mjs", {}), ("ipcasync", "out/ipc.mjs", {})]
        if js.get("echo"):
            runs.append(("control", "out/ipc.mjs", {"IPC_NO_OUTYIELD": "1"}))
        for mode, mod, extra in runs:
            m = "ipcasync" if mode == "control" else mode
            rc, out, err = sh(node + [m, mod, "out/x.wasm", script], d, dict(env, **extra))
            if rc != 0 or not out.strip():
                bad.append("%s: exit %d %s" % (mode, rc, err[-300:]))
                continue
            got[mode] = outs(out)
            if mode != "control" and got[mode] != want:
                diff = [(a, b) for a, b in zip(want + [None] * len(got[mode]), got[mode] + [None] * len(want)) if a != b][:3]
                bad.append("%s differs from Elm; first: %s" % (mode, diff))
        if "control" in got and got["control"] == want:
            bad.append("the control (port values batched) equals Elm: the case does not need R4g")
        res.append((not bad, ("ok order %s (%d outputs: wasm ipc ipcasync = Elm's%s)" % (name, len(want), ", control differs" if "control" in got else ""))
                    if not bad else "FAIL order %s: %s" % (name, "; ".join(bad))))
    return res
