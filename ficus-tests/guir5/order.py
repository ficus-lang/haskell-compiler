"""GUI-R4f and GUI-R4g (GUI planner rev 575): the WASM page and the IPC page against Elm's order and timing, on the cases of
ficus-tests/hostrx/order (GuiLong and GuiPorts from gui-host e822f85, RxDue; NAME.json is ficus-tools/dom/drive.mjs's script).
Elm's outputs come from elm0193's build of the same program under drive.mjs. Modes wasm, ipc and ipcasync (ipc_host asynchronous
with ficusChannel.call, and, as the GUI host with R4g's fic_rx_out_yield, a port value given to the page at once with its
subscriber's sends run nested) must equal Elm's timed outputs. The control of a case with an echo subscriber, ipcasync with
IPC_NO_OUTYIELD=1 (port values batched as before R4g), must differ."""
import json, os, shutil

CASES = ["GuiLong", "RxDue", "GuiPorts"]


def run_cases(elm, home, work, repo, sh, cap):
    src = os.path.join(repo, "ficus-tests", "hostrx", "order")
    elm0193 = os.path.join(os.path.dirname(repo), "bin", "elm0193")
    runtime = os.path.join(repo, "runtime")
    drive = os.path.join(repo, "ficus-tools", "dom", "drive.mjs")
    with open(os.path.join(runtime, "fic_transport_wasm.js"), encoding="utf-8") as f:
        wasm_t = f.read().replace("__FIC_WASM_FILE__", "x.wasm")
    with open(os.path.join(runtime, "fic_transport_ipc.js"), encoding="utf-8") as f:
        ipc_t = f.read()
    env = dict(os.environ, ELM_HOME=home) if home else dict(os.environ)
    res = []
    for name in CASES:
        d = os.path.join(work, "order-" + name)
        shutil.copytree(src, d, ignore=shutil.ignore_patterns("elm-stuff"))
        script = "src/%s.json" % name
        with open(os.path.join(d, script)) as f:
            js = json.load(f)

        def outs(out):
            return [[float(o[0]), o[1], o[2]] for o in json.loads(out)["outs"] if o[1] in js["outs"]]
        rc, out, err = sh([elm0193, "make", "src/%s.elm" % name, "--output=elm.js"], d, env)
        if rc == 0:
            rc, out, err = sh(cap + ["node", "--max-old-space-size=2048", drive, "elm", "elm.js", name, script], d, env)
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
        with open(os.path.join(d, "out", "ipc.mjs"), "w", encoding="utf-8") as f:
            f.write(mjs.replace(wasm_t, ipc_t))
        bad, got = [], {}
        runs = [("wasm", "out/x.mjs", {}), ("ipc", "out/ipc.mjs", {}), ("ipcasync", "out/ipc.mjs", {})]
        if js.get("echo"):
            runs.append(("control", "out/ipc.mjs", {"IPC_NO_OUTYIELD": "1"}))
        for mode, mod, extra in runs:
            m = "ipcasync" if mode == "control" else mode
            rc, out, err = sh(cap + ["node", "--max-old-space-size=2048", drive, m, mod, "out/x.wasm", script], d,
                              dict(env, **extra))
            if rc != 0 or not out.strip():
                bad.append("%s: exit %d %s" % (mode, rc, err[-300:]))
                continue
            got[mode] = outs(out)
            if mode != "control" and got[mode] != want:
                diff = [(a, b) for a, b in zip(want + [None] * len(got[mode]), got[mode] + [None] * len(want)) if a != b][:3]
                bad.append("%s differs from Elm; first: %s" % (mode, diff))
        if "control" in got and got["control"] == want:
            bad.append("the control (port values batched) equals Elm: the case does not need R4g")
        res.append((not bad, ("ok order %s (%d values, wasm ipc ipcasync = Elm%s)" % (name, len(want), ", control differs" if "control" in got else ""))
                    if not bad else "FAIL order %s: %s" % (name, "; ".join(bad))))
    return res
