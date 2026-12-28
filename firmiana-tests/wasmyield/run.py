#!/usr/bin/env python3
"""WASM-yield (runtime/fmn_wasm_yield.h): a browser program keeps its page live during long work, with no change to user code.

fmn/src/WyWork.fmn (Browser.element) starts 1,000 Concurrent processes doing pure work from init; elm/src/WyWork.elm, its elm0193
twin, runs each job behind Process.sleep 0. run.mjs drives each build in jsdom on the real clock (frames: a 16 ms timer; an input
element outside the program gets an event every 4 ms; the port `poke` is sent at 30 ms). Checks:
  1. yield (default budget): log without the `poked` line, port values and final view = elm0193's; at least 2 frames and
     at least 2 views (intermediate counts) and at least 2 input events ran before `done`; poke was sent during the work.
  2. off (FMN_WASM_YIELD_MS=0, the control): the same log, values and view; the page froze (the longest time between two input
     events, maxGap, at least 100 ms), and yield's maxGap is at most a third of that (so the check of 1 can fail).
  3. Elm's order of outside events: the full log (with `poked`, after `total`: the queued work ends before the send, as Elm's
     synchronous drain without the sleeps) is the same for yield, off, and steps (FMN_WASM_YIELD_STEPS=1: one step per call).
Every node run is capped (systemd-run, MemoryMax=4G).
  run.py --elm BIN [--elm-home DIR] [-v]                                     exit 1 on any failure
Needs WASI_SDK_PATH and node."""
import argparse, json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
WS = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "--quiet", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]


def sh(cmd, cwd, env=None):
    p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, timeout=600)
    return p.returncode, p.stdout.decode(), p.stderr.decode()


def drive(args, tmp):
    rc, out, err = sh(CAP + ["node", os.path.join(HERE, "run.mjs")] + args, tmp)
    if rc != 0 or not out.strip():
        return None, "exit %d\n%s%s" % (rc, out[-600:], err[-600:])
    return json.loads(out.strip().splitlines()[-1]), ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", default=os.path.join(WS, "elm-home-difftest", "0.19.3"))
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    if not os.environ.get("WASI_SDK_PATH"):
        print("wasmyield: SKIP (WASI_SDK_PATH is not set)"); return 0
    tmp = tempfile.mkdtemp(dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    home = os.path.join(tmp, "home")
    shutil.copytree(a.elm_home, os.path.join(home, os.path.basename(a.elm_home.rstrip("/"))))
    env = dict(os.environ, ELM_HOME=os.path.join(home, os.path.basename(a.elm_home.rstrip("/"))))
    for d in ("fmn", "elm"):                         # elm0193 and Firmiana must not share elm-stuff
        shutil.copytree(os.path.join(HERE, d), os.path.join(tmp, d), ignore=shutil.ignore_patterns("elm-stuff"))
    bad = 0

    def report(ok, what, detail=""):
        nonlocal bad
        print(("ok   " if ok else "FAIL ") + what + ("" if ok or not detail else "\n" + detail)); bad += 0 if ok else 1

    rc, out, err = sh([os.path.join(WS, "bin", "elm0193"), "make", "src/WyWork.elm", "--output=e.js"], os.path.join(tmp, "elm"), env)
    report(rc == 0, "elm0193 builds the twin", (out + err)[-600:])
    rc2, out2, err2 = sh([os.path.abspath(a.elm), "make", "src/WyWork.fmn", "--output=" + os.path.join(tmp, "w.mjs")], os.path.join(tmp, "fmn"), env)
    report(rc2 == 0, "fmn builds the reactor", (out2 + err2)[-600:])
    if rc or rc2:
        return 1
    wasm = ["wasm", os.path.join(tmp, "w.mjs"), os.path.join(tmp, "w.wasm")]
    runs = {"elm": ["elm", os.path.join(tmp, "elm", "e.js")], "yield": wasm, "off": wasm + ["FMN_WASM_YIELD_MS=0"],
            "steps": wasm + ["FMN_WASM_YIELD_STEPS=1"]}
    res = {}
    for k, args in runs.items():
        res[k], msg = drive(args, tmp)
        report(res[k] is not None, "%s run" % k, msg)
        if res[k] is not None and a.v:
            r = res[k]; print("     frames %d views %d inputs %d pokedDuring %s log %d init %.0f ms done %.0f ms maxGap %.1f ms"
                  % (r["frames"], len(r["views"]), r["inputs"], r["pokedDuring"], len(r["log"]), r["initMs"], r["doneMs"] or -1, r["maxGap"]))
    if any(v is None for v in res.values()):
        return 1
    nopoke = lambda r: [l for l in r["log"] if not l.startswith("poked")]
    e = res["elm"]
    for k in ("yield", "off", "steps"):
        r = res[k]
        same = nopoke(r) == nopoke(e) and r["outs"] == e["outs"] and r["final"] == e["final"]
        report(same, "%s: log (without poked), port values, final view = elm0193" % k,
               "--- got\n%s\n%s\n--- want\n%s\n%s" % ("\n".join(nopoke(r)[-5:]), r["final"], "\n".join(nopoke(e)[-5:]), e["final"]))
    y, o = res["yield"], res["off"]
    report(y["frames"] >= 2 and len(y["views"]) >= 2 and y["inputs"] >= 2 and y["pokedDuring"],
           "yield: frames, views, input events and the poke ran during the work",
           "frames %d views %s inputs %d pokedDuring %s" % (y["frames"], y["views"], y["inputs"], y["pokedDuring"]))
    report(o["maxGap"] >= 100 and y["maxGap"] * 3 <= o["maxGap"], "off (control): the page froze; yield's longest stall is a third or less",
           "maxGap off %.1f ms, yield %.1f ms" % (o["maxGap"], y["maxGap"]))
    report(y["log"] == o["log"] == res["steps"]["log"] and y["log"][-1].startswith("poked") and y["log"][-2].startswith("total"),
           "Elm's order: the poke after the queued work, the same in yield, off and steps", "\n".join(y["log"][-3:]))
    shutil.rmtree(tmp, ignore_errors=True)
    print("wasmyield: %d failed" % bad)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
