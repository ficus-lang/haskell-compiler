#!/usr/bin/env python3
"""R4a (runtime/fmn_host.h): the native reactor of the GUI host against the WASM reactor's own C.

A case is a module src/NAME.elm of this project with a driver script src/NAME.txt (firmiana-tests/hostrx/driver.c documents it).
`make --output=NAME.mjs` (needs WASI_SDK_PATH) leaves the reactor unit NAME.mjs.reactor.c and the program's C in elm-stuff; both
are compiled natively with gcc, ASan+UBSan, FMN_STATS:
  - reference: the unit as it is, the driver defining its WASM imports (dom_more synchronous, as the shim);
  - native: runtime/fmn_host_pre.h + fmn_host.h + the unit + runtime/fmn_host_rx.c, the driver as the hook table (dom_more
    asynchronous: -4 and fmn_rx_dom_more; decode_poll serves a pending decode inside a long call).
RxEvents: both logs must be equal (the `end N` lines as a set: the native park adds an outer call, which moves the sweep), with the
budget off, FMN_WASM_YIELD_STEPS=7 and =1; the native run parks 4 times and serves the pending decode inside the call; both runs
end with live 0 and no sanitizer report. RxApp (R6, native only): the titles (the program's Url.toString of each location) equal
node's URL resolution of the start href, pushUrl and replaceUrl references, the popstate href and the link. RxPark (native only): a park left unanswered refuses the calls that step and stops with nothing alive. RxVec (item 4, native
only): firmiana-tests/wasmports/w3's W3Vec echoes vectors of every kind sent with attachments; its output equals expected/RxVec.txt.
R4d: the native results under FMN_TIME are the virtual delays (the driver ticks on them as on the reference's 0; checked in
RxEvents). RxBudget (R5b, native only): fmn_rx_budget for one call (RxEvents' long update) splits that call and no other.
RxIds (GUI-U1, native only): RxEvents' script with fmn_rx_* calls on ids never issued: ignored, counted, the same log.
RxRestart (R4c, native only): fmn_rx_start after fmn_rx_stop in one process starts a fresh instance: RxEvents' script run twice
(src/RxRestart.txt) gives the same log twice and the same FMN_STATS line (live 0) at both stops, budget off and FMN_WASM_YIELD_STEPS=1.
GUI-R4f/R4g: order_cases.py (GuiLong, RxDue, GuiPorts against Elm's timed outputs under the driver's player, vplay).
T1c-4: mt_cases.py (Concurrent on worker threads in a native .gui).
GUI-R3a: host_cases.py (Firmiana.Host.call: answers, errors, kill, dead tokens, restart).
GUI-R4e: ffi_cases.py (C FFI in a native .gui: async extern tasks, fmn_rx_holds, fmn_post and fmn_ffi_watch, Console refused).
Usage: run.py --elm BIN [--elm-home DIR] [-v]. (ffi_cases.py --elm BIN runs the GUI-R4e cases alone.) Prints one line per check and `hostrx: N cases, F failed`."""
import argparse, difflib, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
RUNTIME = os.path.join(REPO, "runtime")
DRIVER = os.path.join(HERE, "driver.c")
CFLAGS = ["-std=c99", "-ffp-contract=off", "-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined",
          "-DFMN_STATS"]
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]
APP_REFS = ["/a/b?x=1", "c/./d/../e", "../f#frag", "?only=q"]
APP_START = "http://app.localhost/start/page?q=1#h"
APP_LATER = ["http://app.localhost/a/c/e", "http://app.localhost/link/x"]


def sh(args, env=None, cwd=None):
    return subprocess.run(args, env=env, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)


def build(elm, home, work, name, ext=".elm", kinds=("ref", "rx")):
    env = dict(os.environ)
    if home:
        env["ELM_HOME"] = home
    r = sh(CAP + [elm, "make", "src/%s%s" % (name, ext), "--output=out/%s.mjs" % name], env=env, cwd=work)
    if r.returncode != 0:
        return None, "make failed: " + (r.stdout + r.stderr)[-400:]
    nat = os.path.join(work, "elm-stuff", "firmiana-native")
    unit = os.path.join(nat, name + ".mjs.reactor.c")
    rx = os.path.join(nat, name + ".rx.c")
    with open(rx, "w") as f:
        f.write('#include "fmn_host_pre.h"\n#include "fmn_host.h"\n#include "%s.mjs.reactor.c"\n#include "fmn_host_ids.c"\n#include "fmn_host_rx.c"\n' % name)
    exes = {}
    for kind, src, extra in (("ref", unit, ["-Wno-attributes", "-DRX_REF"]), ("rx", rx, ["-I" + RUNTIME])):
        if kind not in kinds:
            continue
        obj = os.path.join(nat, "%s.%s.o" % (name, kind))
        exe = os.path.join(nat, "%s.%s" % (name, kind))
        r = sh(["gcc"] + CFLAGS + extra + ["-c", src, "-o", obj])
        if r.returncode == 0:
            r = sh(["gcc"] + CFLAGS + extra + [DRIVER, obj, "-o", exe, "-lm"])
        if r.returncode != 0:
            return None, "%s compile failed: %s" % (kind, r.stderr[-600:])
        exes[kind] = exe
    return exes, None


def run(exe, script, steps):
    env = dict(os.environ, FMN_TIME="0")
    env.pop("FMN_WASM_YIELD_STEPS", None)
    if steps:
        env["FMN_WASM_YIELD_STEPS"] = steps
    r = sh(CAP + [exe, script], env=env)
    return r.returncode, r.stdout, r.stderr


def clean(rc, err):
    """problems of a run: exit code, sanitizer reports, objects alive"""
    bad = []
    if rc != 0:
        bad.append("exit %d" % rc)
    if "AddressSanitizer" in err or "runtime error" in err or "LeakSanitizer" in err:
        bad.append("sanitizer report")
    m = re.search(r"FMN_STATS: .*?live (\d+)", err)
    if m is None or m.group(1) != "0":
        bad.append("live %s" % (m.group(1) if m else "?"))
    return bad


def split_ends(log):
    lines = log.splitlines()
    return [l for l in lines if not l.startswith("end ")], sorted(l for l in lines if l.startswith("end "))


def rx_stats(err):
    m = re.search(r"rx: parks (\d+) slices (\d+) served (\d+) polls (\d+) maxgap_us (\d+)", err)
    return tuple(int(x) for x in m.groups()) if m else None


def rx_delays(err):
    m = re.search(r"rx: delays ?([-0-9.e,]*)", err)
    return [float(x) for x in m.group(1).split(",") if x] if m else None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home")
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    if not os.environ.get("WASI_SDK_PATH"):
        print("hostrx: SKIP (WASI_SDK_PATH is not set)")
        return 0
    work = tempfile.mkdtemp(prefix="hostrx-")
    cases = failed = 0
    rx_default = None
    try:
        shutil.copy(os.path.join(HERE, "elm.json"), work)
        shutil.copytree(os.path.join(HERE, "src"), os.path.join(work, "src"))
        # RxEvents: reference against native, three budgets
        exes, why = build(a.elm, a.elm_home, work, "RxEvents")
        script = os.path.join(HERE, "src", "RxEvents.txt")
        for steps in ("", "7", "1"):
            cases += 1
            name = "RxEvents steps=%s" % (steps or "default")
            if exes is None:
                failed += 1; print("FAIL %s: %s" % (name, why)); continue
            rc1, out1, err1 = run(exes["ref"], script, steps)
            rc2, out2, err2 = run(exes["rx"], script, steps)
            bad = ["reference: " + b for b in clean(rc1, err1)] + ["native: " + b for b in clean(rc2, err2)]
            if split_ends(out1) != split_ends(out2):
                bad.append("logs differ")
            st = rx_stats(err2)
            if st is None or st[0] != 4 or st[2] != 1 or "not served" in err2:
                bad.append("native stats %s (want 4 parks, 1 decode served in the call)" % (st,))
            dl = rx_delays(err2)
            if not dl or any(d < 0 for d in dl) or dl[:7] != [1, 1, 98, 1, 99, 1, 99]:
                bad.append("native delays %s (R4d: the virtual delays: 1 ms timers, the 100 ms sleeps from 2 and 1 ms on)" % (dl,))
            if out1.count("\nport ") < 10:
                bad.append("too few port messages")
            if bad:
                failed += 1
                print("FAIL %s: %s" % (name, "; ".join(bad)))
                if a.v:
                    print("\n".join(list(difflib.unified_diff(out1.splitlines(), out2.splitlines(), "reference", "native", lineterm=""))[:40]))
            else:
                print("ok %s (parks %d, slices %d, decode_poll gap max %d us, %d delays, max %g)" % (name, st[0], st[1], st[4], len(dl), max(dl)))
            if steps == "":
                rx_default = out2
        # RxBudget (R5b, native only): RxEvents' script with fmn_rx_budget(1) before the long update (ev 6, 300 tasks): that call
        # stops on its budget (FMN_TIME: 512 steps instead of 4096) and no other does; the log equals the run without it
        cases += 1
        if exes is None:
            failed += 1; print("FAIL RxBudget: %s" % why)
        else:
            with open(script) as f:
                text = f.read()
            bscript = os.path.join(work, "RxBudget.txt")
            with open(bscript, "w") as f:
                f.write(text.replace("\nev 6 {}\n", "\nbudget 1\nev 6 {}\n", 1))
            rc, out, err = run(exes["rx"], bscript, "")
            st = rx_stats(err)
            m = re.search(r"rx: budget slices (\d+)", err)
            bad = clean(rc, err)
            if out != rx_default:
                bad.append("log differs from RxEvents' native log")
            if m is None or int(m.group(1)) < 1 or st is None or st[1] != int(m.group(1)):
                bad.append("slices: budget %s, all %s (want >= 1, all of them in the budget's call)" % (m and m.group(1), st and st[1]))
            if bad:
                failed += 1; print("FAIL RxBudget: %s" % "; ".join(bad))
            else:
                print("ok RxBudget (%s slices in the call)" % m.group(1))
        # RxPark: a park left unanswered (native only): decode allowed, stepping calls refused, stop with nothing alive
        cases += 1
        if exes is None:
            failed += 1; print("FAIL RxPark: %s" % why)
        else:
            rc, out, err = run(exes["rx"], os.path.join(HERE, "src", "RxPark.txt"), "")
            with open(os.path.join(HERE, "expected", "RxPark.txt")) as f:
                want = f.read()
            bad = clean(rc, err) + ([] if out == want else ["output differs from expected/RxPark.txt"])
            if bad:
                failed += 1; print("FAIL RxPark: %s" % "; ".join(bad))
            else:
                print("ok RxPark")
        # RxIds (GUI-U1, native only): RxEvents' script with two blocks of fmn_rx_* calls whose ids, tickets and tokens were never
        # issued (or already used: tickets 1 and 2), on ports and features the program has and has not (Http, File, raf, Browser.Dom,
        # watches): the log equals the plain run's, every bogus call reports error 0, FMN_STATS counts each ("rx: unknown ids"), no
        # sanitizer report (the calls get invalid pointers that must not be read), live 0
        bogus = ["send 99", "send -1", "send 2147483647", "send report", "check 99", "check report", "decode 999", "decode 0",
                 "evsend 4294967295", "evsend 987654", "evsend 1", "drop 987654", "drop 2", "rel 2147483647", "rel 0",
                 "glob 1234 999", "domdone 99999", "raf 77777", "cmp -5", "cmp 0", "cmp 196609", "hd 4242", "hp 31337", "fd -1",
                 "more 5555", "ready 7777", "ready -3", "ready 0"]
        with open(os.path.join(HERE, "src", "RxEvents.txt")) as f:
            plain = f.read().splitlines()
        ids_script, firsts = [], {"frame": 0, "send poke 3": 0}
        for l in plain:
            ids_script.append(l)
            if l in firsts and firsts[l] == 0:
                firsts[l] = 1
                ids_script += ["bogus " + b for b in bogus]
        ids_path = os.path.join(work, "RxIds.txt")
        with open(ids_path, "w") as f:
            f.write("\n".join(ids_script) + "\n")
        for steps in ("", "1"):
            cases += 1
            name = "RxIds steps=%s" % (steps or "default")
            if exes is None:
                failed += 1; print("FAIL %s: %s" % (name, why)); continue
            rc1, out1, err1 = run(exes["rx"], os.path.join(HERE, "src", "RxEvents.txt"), steps)
            rc2, out2, err2 = run(exes["rx"], ids_path, steps)
            bad = clean(rc2, err2)
            ends = [l for l in out2.splitlines() if l == "end 999"]       # the bogus glob's event id, ended for the host (dom_end)
            if len(ends) != 2 or out1.splitlines() != [l for l in out2.splitlines() if l != "end 999"]:
                bad.append("the log differs from the plain run's (besides the 2 lines end 999: %d)" % len(ends))
            lines = [l for l in err2.splitlines() if l.startswith("bogus ")]
            if len(lines) != 2 * len(bogus) or any(not l.endswith(" error 0") for l in lines):
                bad.append("bogus calls: %d of %d, with errors %s" % (len(lines), 2 * len(bogus), [l for l in lines if not l.endswith(" error 0")][:3]))
            n1 = re.findall(r"FMN_STATS rx: unknown ids (\d+)", err1)
            n2 = re.findall(r"FMN_STATS rx: unknown ids (\d+)", err2)
            if len(n1) != 1 or len(n2) != 1 or int(n2[0]) != int(n1[0]) + 2 * len(bogus):
                bad.append("unknown ids %s, plain %s, want plain + %d" % (n2, n1, 2 * len(bogus)))
            if bad:
                failed += 1; print("FAIL %s: %s" % (name, "; ".join(bad)))
            else:
                print("ok %s (%d bogus calls ignored and counted, the log as the plain run's)" % (name, 2 * len(bogus)))
        # RxRestart (R4c, native only): RxEvents' script twice in one process (start, events, stop, start again, events, stop): the
        # second run's log equals the first, both teardowns report the same FMN_STATS line with live 0, no sanitizer report
        for steps in ("", "1"):
            cases += 1
            name = "RxRestart steps=%s" % (steps or "default")
            if exes is None:
                failed += 1; print("FAIL %s: %s" % (name, why)); continue
            rc, out, err = run(exes["rx"], os.path.join(HERE, "src", "RxRestart.txt"), steps)
            bad = clean(rc, err)
            runs, cur = [], []
            for l in out.splitlines():
                cur.append(l)
                if l.startswith("stop -> "):
                    runs.append(cur); cur = []
            stats = re.findall(r"FMN_STATS: .*", err)
            if len(runs) != 2 or cur:
                bad.append("%d runs, want 2 ending in stop" % len(runs))
            elif runs[0] != runs[1]:
                bad.append("the second run's log differs from the first")
                if a.v:
                    print("\n".join(list(difflib.unified_diff(runs[0], runs[1], "run 1", "run 2", lineterm=""))[:40]))
            elif runs[0][-1] != "stop -> 0" or runs[0].count("start -> -1") != 1:
                bad.append("start or stop result: %s" % [l for l in runs[0] if l.startswith(("start", "stop"))])
            if len(stats) != 2 or stats[0] != stats[1] or any(not re.search(r" live 0 ", x) for x in stats):
                bad.append("FMN_STATS lines %s, want 2 equal ones with live 0" % [x[:60] for x in stats])
            if bad:
                failed += 1; print("FAIL %s: %s" % (name, "; ".join(bad)))
            else:
                print("ok %s (%d lines per run)" % (name, len(runs[0])))
        # RxApp: R6, native only, against node's URL
        cases += 1
        exes, why = build(a.elm, a.elm_home, work, "RxApp", ".elm", ("rx",))
        if exes is None:
            failed += 1; print("FAIL RxApp: %s" % why)
        else:
            js = "let b=%s;const o=[b];for(const r of %s){b=new URL(r,b).href;o.push(b)}console.log(JSON.stringify(o.concat(%s)))" % (
                json.dumps(APP_START), json.dumps(APP_REFS), json.dumps(APP_LATER))
            want = json.loads(sh(["node", "-e", js]).stdout)
            rc, out, err = run(exes["rx"], os.path.join(HERE, "src", "RxApp.txt"), "")
            titles = [l[6:] for l in out.splitlines() if l.startswith("title ")]
            bad = clean(rc, err)
            if titles != want:
                bad.append("titles %s, want %s" % (titles, want))
            if bad:
                failed += 1; print("FAIL RxApp: %s" % "; ".join(bad))
            else:
                print("ok RxApp (%d locations)" % len(titles))
        # RxVec: W3 attachments natively (item 4), on wasm-ports' W3Vec (an echo of every incoming vector port)
        cases += 1
        vwork = os.path.join(work, "w3")
        shutil.copytree(os.path.join(REPO, "firmiana-tests", "wasmports", "w3"), vwork, ignore=shutil.ignore_patterns("elm-stuff", "out"))
        exes, why = build(a.elm, a.elm_home, vwork, "W3Vec", ".fmn", ("rx",))
        if exes is None:
            failed += 1; print("FAIL RxVec: %s" % why)
        else:
            rc, out, err = run(exes["rx"], os.path.join(HERE, "src", "RxVec.txt"), "")
            with open(os.path.join(HERE, "expected", "RxVec.txt")) as f:
                want = f.read()
            bad = clean(rc, err)
            if out != want:
                bad.append("output differs from expected/RxVec.txt")
                if a.v:
                    print("\n".join(difflib.unified_diff(want.splitlines(), out.splitlines(), "expected", "native", lineterm="")))
            if bad:
                failed += 1; print("FAIL RxVec: %s" % "; ".join(bad))
            else:
                print("ok RxVec (%d port messages)" % out.count("\nport "))
        # GUI-R4e: C FFI in a native .gui (ffi_cases.py: RxAsync, RxAsyncGreedy, RxPost, RxConsole)
        sys.path.insert(0, HERE)
        import ffi_cases
        for ok, line in ffi_cases.run_cases(os.path.abspath(a.elm), a.elm_home, work, sh, run, clean, CAP):
            cases += 1
            failed += 0 if ok else 1
            print(line)
        # GUI-R3a: Firmiana.Host.call (host_cases.py)
        import host_cases
        for ok, line in host_cases.run_cases(a.elm, a.elm_home, work, build, run, clean):
            cases += 1
            failed += 0 if ok else 1
            print(line)
        # T1c-4: worker threads in a native .gui (mt_cases.py)
        import mt_cases
        for ok, line in mt_cases.run_cases(os.path.abspath(a.elm), a.elm_home, work, sh, CAP):
            cases += 1
            failed += 0 if ok else 1
            print(line)
        # GUI-R4f, GUI-R4g: order and timing against Elm's on the GUI host's virtual clock (order_cases.py)
        import order_cases
        for ok, line in order_cases.run_cases(os.path.abspath(a.elm), a.elm_home, work, run, clean, CAP, sh):
            cases += 1
            failed += 0 if ok else 1
            print(line)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print("hostrx: %d cases, %d failed" % (cases, failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
