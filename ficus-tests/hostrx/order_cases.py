"""GUI-R4f and GUI-R4g (GUI planner rev 575): the native reactor against Elm's order and timing, on gui-host's GuiLong and GuiPorts
(e822f85; here src/RxLong.elm and src/RxPorts.elm). The driver plays the GUI host's virtual clock (driver.c `vplay`: a result d >= 0
is the page's setTimeout(d), at least 1 ms; -3 continued after the echo subscribers' sends, which go in with the page's budget 4).
The expected outputs (expected/RxLong.json, expected/RxPorts.json, [ms, port, value]) are Elm's: elm0193's build of the same
programs under ficus-tools/dom/drive.mjs with gui-host's scripts (drive.mjs "echo" for GuiPorts' echo subscriber).
  - RxLong (R4f): a click whose update queues 20000 tasks, run with fic_rx_budget(4): Elm's "done" comes 1 ms after the click (the
    port manager's sleep 0). Before R4f the timers already due at the clock after the sliced work came back as 0, which the host
    answers as 1 virtual ms each (55, not 51); the driver counts such zeros (rx: zero delays) and there must be none.
  - RxPorts (R4g): ask's subscriber echoes on reply at once; the port_out hook calls fic_rx_out_yield, the echo goes in by
    fic_rx_send in the nested window: Elm's order. RxPortsNoStop (the control: no fic_rx_out_yield) must differ.
Every run: exit 0, no sanitizer report, FIC_STATS live 0."""
import json, os, re

HERE = os.path.dirname(os.path.abspath(__file__))
SENDS = ((50, 1), (100, 2), (100, 3), (200, 9), (300, 4))
SCRIPTS = {
    "RxLong": "vplay\nstart 0 null http://localhost/\nvat 50\nbudget 4\nev 1 {}\nvat 150\nbudget 4\nev 1 {}\nvat 300\nstop\n",
    "RxPorts": "vplay\nvecho ask reply echo_ stop\nstart 0 null http://localhost/\n"
               + "".join("vat %d\nbudget 4\nsend inn %d\n" % s for s in SENDS) + "vat 400\nstop\n",
}
SCRIPTS["RxPortsNoStop"] = SCRIPTS["RxPorts"].replace(" stop\n", "\n", 1)
OUTS = {"RxLong": ["out"], "RxPorts": ["note", "ask"]}


def outputs(out, ports):
    """the driver's '@T port NAME JSON' lines of the given ports as [ms, port, value]"""
    res = []
    for l in out.splitlines():
        if l.startswith("@"):
            t, _, name, v = l.split(" ", 3)
            if name in ports:
                res.append([float(t[1:]), name, json.loads(v)])
    return res


def run_cases(elm, home, work, build, run, clean):
    """[(ok, line)]"""
    res = []
    for prog in ("RxLong", "RxPorts"):
        exes, why = build(elm, home, work, prog, ".elm", ("rx",))
        with open(os.path.join(HERE, "expected", prog + ".json")) as f:
            want = [[float(o[0]), o[1], o[2]] for o in json.load(f)]
        for case in ([prog] if prog == "RxLong" else [prog, prog + "NoStop"]):
            if exes is None:
                res.append((False, "FAIL %s: %s" % (case, why)))
                continue
            sp = os.path.join(work, case + ".txt")
            with open(sp, "w") as f:
                f.write(SCRIPTS[case])
            rc, out, err = run(exes["rx"], sp, "")
            got = outputs(out, OUTS[prog])
            m = re.search(r"rx: zero delays (\d+)", err)
            zeros = int(m.group(1)) if m else -1
            bad = clean(rc, err)
            if case.endswith("NoStop"):
                if got == want:
                    bad.append("the control equals Elm: the case does not need fic_rx_out_yield")
            else:
                if got != want:
                    diff = [(a, b) for a, b in zip(want + [None] * len(got), got + [None] * len(want)) if a != b][:4]
                    bad.append("differs from Elm (%d values, want %d); first: %s" % (len(got), len(want), diff))
                if zeros != 0:
                    bad.append("%d results 0 (a timer due at the clock left to the host)" % zeros)
            res.append((not bad, ("ok %s (%d values)" % (case, len(got))) if not bad else "FAIL %s: %s" % (case, "; ".join(bad))))
    return res


if __name__ == "__main__":     # these cases alone: order_cases.py --elm BIN [--elm-home DIR]
    import argparse, shutil, sys, tempfile
    sys.path.insert(0, HERE)
    import run as R
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home")
    a = ap.parse_args()
    if not os.environ.get("WASI_SDK_PATH"):
        print("hostrx order: SKIP (WASI_SDK_PATH is not set)"); sys.exit(0)
    w = tempfile.mkdtemp(prefix="hostrx-order-")
    try:
        shutil.copy(os.path.join(HERE, "elm.json"), w)
        shutil.copytree(os.path.join(HERE, "src"), os.path.join(w, "src"))
        lines = run_cases(os.path.abspath(a.elm), a.elm_home, w, R.build, R.run, R.clean)
    finally:
        shutil.rmtree(w, ignore_errors=True)
    for ok, line in lines:
        print(line)
    print("hostrx order: %d cases, %d failed" % (len(lines), sum(1 for ok, _ in lines if not ok)))
    sys.exit(1 if any(not ok for ok, _ in lines) else 0)
