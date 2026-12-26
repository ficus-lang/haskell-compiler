"""GUI-R4f, GUI-R4g (GUI planner rev 575): the native reactor's order and timing against Elm's, on the GUI host's virtual clock.
Each case of order/src (NAME.elm with NAME.json, firmiana-tools/dom/drive.mjs's script: "until", "outs" (with "event": the time
each listener returns), "events", "sends", "echo")
runs as Elm's build (bin/elm0193) under drive.mjs, whose virtual clock gives each port output its time, and natively (built as the
GUI host's app is, `make --target=native --output=X.gui` with ffi_cases.py's stub gui-native: the driver is the host; ASan+UBSan,
FMN_STATS; the unit of `make --output=NAME.mjs` that run.py's other cases use did not show R4f) under the driver's player (`vplay`: the GUI host's handling of results, R5b's
budget of 4 ms for sends, events and frames, a result d as the page's setTimeout(d) of at least 1 ms, echo subscribers whose
send-backs go to fmn_rx_send after the call, with fmn_rx_out_yield: `vecho ... stop`). The timed outputs of the script's "outs"
must be equal.
  - GuiLong (gui-host e822f85, R4f): 20000 Task.perform messages after a click; Elm's "done" at 51 (and 151).
  - RxDue (R4f): two timers due at 10, the first cut by the budget; the second runs at 10, as in Elm (on the pages too: guir5/order.py).
  - GuiPorts (gui-host e822f85, R4g): ports both ways, an echo subscriber that sends back inside the subscriber; with
    fmn_rx_out_yield the send-backs run as Elm's nested send. The control without it must differ (the order before R4g).
    out_yield_all (GUI-R4f2, the GUI host's first R4g run, outs[42]): fmn_rx_out_yield after every output, also those no
    subscriber answers (note): no other timer may run before the subscriber's sends.
  - RxTiming (GUI-R4f2, gui-host BETiming): a click's update sets a Task and a port output (the port's sleep(0)); a timer due
    at the click's instant runs after the click's call, not inside it (Elm: after the listener). The events and sends at T come
    before the program's timers at T (`vto`), as on the GUI host's page.
Every native run: exit 0, no sanitizer report, live 0."""
import json, os, shutil, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
WS = os.path.dirname(REPO)
DRIVE = os.path.join(REPO, "firmiana-tools", "dom", "drive.mjs")
CASES = ["GuiLong", "RxDue", "GuiPorts", "RxTiming"]


def script(js, stop):
    """the driver's script for drive.mjs's script js"""
    lines = ["vplay"]
    for o, i, pre in js.get("echo", []):
        lines.append("vecho %s %s %s%s" % (o, i, pre.replace(" ", "_"), " " + stop if stop else ""))
    lines.append("start 0 null http://localhost/")
    acts = [(t, 0, "ev 1 {}") for t, _, _, _ in js.get("events", [])]                     # the cases' one handler: hid 1
    acts += [(t, 1, "send %s %s" % (p, json.dumps(v))) for t, p, v in js.get("sends", [])]
    for t, _, a in sorted(acts, key=lambda x: (x[0], x[1])):
        lines += ["vto %d" % t, "budget 4", a]
    lines += ["vat %d" % js["until"], "stop"]
    return "\n".join(lines) + "\n"


def native_outs(out, outs):
    res = []
    for l in out.splitlines():
        if l.startswith("@") and l.split(" ")[1:] == ["event"]:     # GUI-R4f2: the listener returns
            if "event" in outs:
                res.append([int(float(l.split(" ")[0][1:])), "event"])
        elif l.startswith("@"):
            t, _, name, v = l.split(" ", 3)
            if name in outs:
                res.append([int(float(t[1:])), name, json.loads(v)])
    return res


def run_cases(elm, home, work, run, clean, cap, sh):
    """[(ok, line)]"""
    import ffi_cases
    res = []
    pw = os.path.join(work, "order-prefix")
    os.makedirs(pw)
    pre, why = ffi_cases.prefix(elm, pw, sh)
    if pre is None:
        return [(False, "FAIL order: " + why)]
    d = os.path.join(work, "order")
    shutil.copytree(os.path.join(HERE, "order"), d, ignore=shutil.ignore_patterns("elm-stuff"))
    env = dict(os.environ)
    if home:
        env["ELM_HOME"] = home
    for name in CASES:
        r = sh([os.path.join(WS, "bin", "elm0193"), "make", "src/%s.elm" % name, "--output=elm-%s.js" % name], env=env, cwd=d)
        if r.returncode != 0:
            res.append((False, "FAIL %s: elm0193: %s" % (name, (r.stdout + r.stderr)[-400:])))
            continue
        with open(os.path.join(d, "src", name + ".json")) as f:
            js = json.load(f)
        with open(os.path.join(d, "drive-%s.json" % name), "w") as f:      # drive.mjs's ports: "event" is its own record
            json.dump(dict(js, outs=[o for o in js["outs"] if o != "event"]), f)
        r = sh(cap + ["node", "--max-old-space-size=2048", DRIVE, "elm", "elm-%s.js" % name, name, "drive-%s.json" % name], env=env, cwd=d)
        if r.returncode != 0:
            res.append((False, "FAIL %s: Elm's run: %s" % (name, r.stderr[:400])))
            continue
        want = [o[:2] if o[1] == "event" else o for o in json.loads(r.stdout)["outs"] if o[1] in js["outs"]]   # "event": its time
        r = sh(cap + [os.path.join(pre, "bin", "fmn"), "make", "src/%s.elm" % name, "--target=native", "--output=%s.gui" % name,
                      "--id=" + name.lower(), "--cc=" + os.path.join(pw, "cc")], env=env, cwd=d)
        if r.returncode != 0:
            res.append((False, "FAIL %s: native build: %s" % (name, (r.stdout + r.stderr)[-600:])))
            continue
        app = os.path.join(d, name + ".gui")
        for stop in (("stop", "stopall", "") if js.get("echo") else ("",)):
            label = name + ("" if not js.get("echo") else {"stop": " out_yield", "stopall": " out_yield_all", "": " control"}[stop])
            sp = os.path.join(d, label.replace(" ", "_") + ".txt")
            with open(sp, "w") as f:
                f.write(script(js, stop))
            rc, out, err = run(app, sp, "")
            got = native_outs(out, js["outs"])
            bad = clean(rc, err)
            control = js.get("echo") and not stop
            if control:
                if got == want:
                    bad.append("the control (no fmn_rx_out_yield) equals Elm: the case does not reach R4g")
            elif got != want:
                first = next((i for i in range(min(len(got), len(want))) if got[i] != want[i]), min(len(got), len(want)))
                bad.append("differs from Elm at output %d: native %s, Elm %s" % (first, got[first:first + 2], want[first:first + 2]))
            if bad:
                res.append((False, "FAIL %s: %s" % (label, "; ".join(bad))))
            else:
                res.append((True, "ok %s (%d outputs%s)" % (label, len(want), ", differs from Elm as before R4g" if control else " equal to Elm's, with their times")))
    return res


if __name__ == "__main__":     # these cases alone: order_cases.py --elm BIN [--elm-home DIR]
    import argparse, sys, tempfile
    sys.path.insert(0, HERE)
    import run as R
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home")
    a = ap.parse_args()
    w = tempfile.mkdtemp(prefix="hostrx-order-")
    try:
        lines = run_cases(os.path.abspath(a.elm), a.elm_home, w, R.run, R.clean, R.CAP, R.sh)
    finally:
        shutil.rmtree(w, ignore_errors=True)
    for ok, line in lines:
        print(line)
    print("hostrx order: %d cases, %d failed" % (len(lines), sum(1 for ok, _ in lines if not ok)))
    sys.exit(1 if any(not ok for ok, _ in lines) else 0)
