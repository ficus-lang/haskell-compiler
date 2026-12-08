"""GUI-R4f and GUI-R4g (GUI planner rev 575): the WASM page and the IPC page against Elm's order and timing on gui-host's GuiLong and
GuiPorts (ficus-tests/hostrx/src/RxLong.elm and RxPorts.elm; Elm's outputs in ficus-tests/hostrx/expected/*.json, from elm0193's
build under ficus-tools/dom/drive.mjs with the same scripts). Modes wasm, ipc and ipcasync (ipc_host asynchronous with
ficusChannel.call, and, as the GUI host with R4g's fic_rx_out_yield, a port value given to the page at once with its subscriber's
sends run nested) must equal Elm's outputs. The control, RxPorts in ipcasync with IPC_NO_OUTYIELD=1 (port values batched as before
R4g), must differ."""
import json, os, shutil

SCRIPTS = {
    "RxLong": {"until": 300, "outs": ["out"],
               "events": [[50, "click", "#b", {"class": "MouseEvent"}], [150, "click", "#b", {"class": "MouseEvent"}]]},
    "RxPorts": {"until": 400, "outs": ["note", "ask"], "echo": [["ask", "reply", "echo "]],
                "sends": [[50, "inn", 1], [100, "inn", 2], [100, "inn", 3], [200, "inn", 9], [300, "inn", 4]]},
}


def run_cases(elm, home, work, repo, sh, cap):
    hostrx = os.path.join(repo, "ficus-tests", "hostrx")
    runtime = os.path.join(repo, "runtime")
    drive = os.path.join(repo, "ficus-tools", "dom", "drive.mjs")
    res = []
    for name, script in SCRIPTS.items():
        d = os.path.join(work, "order-" + name)
        os.makedirs(os.path.join(d, "src"))
        shutil.copy(os.path.join(hostrx, "elm.json"), d)
        shutil.copy(os.path.join(hostrx, "src", name + ".elm"), os.path.join(d, "src"))
        with open(os.path.join(d, "script.json"), "w") as f:
            json.dump(script, f)
        with open(os.path.join(hostrx, "expected", name + ".json")) as f:
            want = [[float(o[0]), o[1], o[2]] for o in json.load(f)]
        rc, out, err = sh([elm, "make", "src/%s.elm" % name, "--output=out/x.mjs"], d, dict(os.environ, ELM_HOME=home))
        if rc != 0:
            res.append((False, "FAIL order %s: make failed\n%s" % (name, (out + err)[-600:])))
            continue
        with open(os.path.join(d, "out", "x.mjs"), encoding="utf-8") as f:
            mjs = f.read()
        with open(os.path.join(runtime, "fic_transport_wasm.js"), encoding="utf-8") as f:
            wasm_t = f.read().replace("__FIC_WASM_FILE__", "x.wasm")
        with open(os.path.join(runtime, "fic_transport_ipc.js"), encoding="utf-8") as f:
            ipc_t = f.read()
        with open(os.path.join(d, "out", "ipc.mjs"), "w", encoding="utf-8") as f:
            f.write(mjs.replace(wasm_t, ipc_t))
        bad, got = [], {}
        runs = [("wasm", "out/x.mjs", {}), ("ipc", "out/ipc.mjs", {}), ("ipcasync", "out/ipc.mjs", {})]
        if name == "RxPorts":
            runs.append(("control", "out/ipc.mjs", {"IPC_NO_OUTYIELD": "1"}))
        for mode, mod, extra in runs:
            m = "ipcasync" if mode == "control" else mode
            rc, out, err = sh(cap + ["node", "--max-old-space-size=2048", drive, m, mod, "out/x.wasm", "script.json"], d,
                              dict(os.environ, **extra))
            if rc != 0 or not out.strip():
                bad.append("%s: exit %d %s" % (mode, rc, err[-300:]))
                continue
            got[mode] = [[float(o[0]), o[1], o[2]] for o in json.loads(out)["outs"] if o[1] in script["outs"]]
            if mode != "control" and got[mode] != want:
                diff = [(a, b) for a, b in zip(want + [None] * len(got[mode]), got[mode] + [None] * len(want)) if a != b][:3]
                bad.append("%s differs from Elm; first: %s" % (mode, diff))
        if "control" in got and got["control"] == want:
            bad.append("the control (port values batched) equals Elm: the case does not need R4g")
        res.append((not bad, ("ok order %s (%d values, wasm ipc ipcasync = Elm%s)" % (name, len(want), ", control differs" if name == "RxPorts" else ""))
                    if not bad else "FAIL order %s: %s" % (name, "; ".join(bad))))
    return res
