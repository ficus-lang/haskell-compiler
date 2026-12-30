#!/usr/bin/env python3
"""T1c-4 review (docs/notes/T1C-4-REVIEW.md): workers in a native .gui (runtime/fmn_mt_rx.h, runtime/fmn_host_rx.c). gui/src/GrApp.fmn and
GrIo.fmn are built as firmiana-tests/hostrx/mt_cases.py builds (hostrx's driver.c as the stub host) and run on its scripts, real clock:
  asan  ASan+UBSan, FMN_STATS (the teardown drops the globals: live 0 at every stop)
  rel   ASan+UBSan without FMN_STATS: the teardown of a released program, whose top-level constants stay (fmn_host.h, Restart)
  tsan  ThreadSanitizer, FMN_STATS
A FINDING case is expected to go wrong on the reviewed runtime (57166011, bin/elmficMT7) and says REPRODUCED or `not reproduced`;
with --fixed it must be clean, as the stress cases (ok / FAIL):
  GrIo      [M1] a .gui that spawns and uses Console does not compile (fmn_rx_reset assigns to fmn_io_code, a macro in an MT
            program); GrFlags: nor does one whose program takes flags (GrApp: an Int), which includes fmn_io.h too. GrIoPatched:
            GrIo with that one line corrected in the C: both scenes, a stop and a second run. The cases below are built with the
            same correction (GrApp takes flags)
  GrToken   [S1] a thread of the user's C completes an asynchronous extern task of the run before the restart: the new run's first
            token has the same number, so its process gets the old result. GrToken2: the new run's token was completed already, and
            the process exits 1 (`completed twice`)
  GrRestart the host stops the program at six different moments while four domains talk (a global Lazy value forced by a worker,
            Strings of workers in the app's string cache, calls of the user's C, a posting thread of the user's own) and starts it
            again; between two of the runs a start that fails on its flags
  GrKill    domains killed while their calls and sends wait, also with every call sliced (FMN_WASM_YIELD_STEPS=1)

  python3 firmiana-tests/t1c4r/gui.py --elm B --elm-home H [--only a,b] [--fixed] [--runs 3] [--keep DIR]"""
import argparse, glob, json, os, re, shutil, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "hostrx"))
import ffi_cases
import run as HR

CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--"]
ASAN = ["-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined"]
FLAV = {"asan": ASAN + ["-DFMN_STATS"], "rel": ASAN, "tsan": ["-g", "-fsanitize=thread", "-DFMN_STATS"]}
START0 = "start 0 null http://localhost/\nframe\ndom on\n"                      # GrIo: no flags
START = "start 1 7 http://localhost/\nframe\ndom on\n"                          # GrApp: an Int
NOSTART = 'start 1 "x" http://localhost/\nstop\n'                               # a start that fails on its flags (-2), and its stop
RESTART = ("".join(START + "send go 1\nloop greedy %d\nstop\n" % ms + (NOSTART if ms == 90 else "") for ms in (40, 25, 90, 10, 60, 150))
           + START + "send go 4\nloop greedy 300\nstop\n")
CASES = [
    dict(name="GrRestart", app="GrApp", patch=True, flavours=["rel", "asan", "tsan"], workers=[1, 4], script=RESTART, want=["off 0"], stops=7, failed=1),
    dict(name="GrKill", app="GrApp", patch=True, flavours=["asan", "tsan"], workers=[0, 1, 4], steps=["", "1"], stops=1,
         script=START + "send go 5\nloop greedy 60000\nstop\n", want=["killed 6"], timed=True),
    dict(name="GrToken", app="GrApp", patch=True, flavours=["asan"], workers=[0, 4], finding="S1", stops=2,
         script=START + "send go 2\nloop greedy 20\nstop\n" + START + "send go 3\nloop hold 3000\nstop\n", want=["slow 22"],
         note="a completion by the user's thread of a token of the run before the restart is taken for the new run's"),
    dict(name="GrToken2", app="GrApp", patch=True, flavours=["asan"], workers=[0, 4], finding="S1", stops=2,
         script=START + "send go 2\nloop greedy 20\nstop\n" + START + "send go 6\nloop greedy 3000\nstop\n", want=["slow 33"],
         note="the same completion after the new run's first token was completed: the process exits 1, `completed twice`"),
    dict(name="GrIo", app="GrIo", flavours=["asan"], workers=[], finding="M1", note="a .gui with workers and Console does not compile"),
    dict(name="GrFlags", app="GrApp", flavours=["asan"], workers=[], finding="M1", note="a .gui with workers and flags (an Int) does not compile"),
    dict(name="GrIoPatched", app="GrIo", flavours=["asan", "tsan"], workers=[0, 2], patch=True, stops=2,
         script=START0 + "send go 1\nloop greedy 2000\nsend go 2\nloop greedy 300\nsend go 1\nloop greedy 300\nstop\n" + START0 + "send go 1\nloop greedy 2000\nstop\n",
         want=["printed 2", "printed 0", "printed 2", "printed 2"]),
]


def build(elm, home, work, flav, app, patch):
    """the .gui of app in flavour flav: (path, None) or (None, the compiler's words)"""
    w = os.path.join(work, flav)
    if not os.path.exists(os.path.join(w, "prefix")):
        os.makedirs(w)
        pre, why = ffi_cases.prefix(elm, w, HR.sh, FLAV[flav])
        if pre is None: return None, "the stub host: " + why
        with open(os.path.join(w, "cc"), "w") as f:      # T1C4R_FIX_IO: finding M1's line corrected in the C before it is compiled
            f.write("#!/bin/sh\nif [ -n \"$T1C4R_FIX_IO\" ]; then for a in \"$@\"; do case \"$a\" in *.rx.c) sed -i 's/^  fmn_io_code = -1;$/  fmn_io_code_at = -1;/' \"$a\";; esac; done; fi\n"
                    "exec gcc %s \"$@\"\n" % " ".join(FLAV[flav]))
    d = os.path.join(w, app + ("-patched" if patch else ""))
    exe = os.path.join(d, app + ".gui")
    if os.path.exists(d): return (exe, None) if os.path.exists(exe) else (None, "built before, and failed")
    shutil.copytree(os.path.join(HERE, "gui"), d, ignore=shutil.ignore_patterns("elm-stuff"))
    p = os.path.join(d, "elm.json"); m = json.load(open(p))
    m["firmiana"] = {"c-ffi": {"sources": ["c/gr.c"], "include-dirs": [ffi_cases.RUNTIME], "cflags": []}}
    json.dump(m, open(p, "w"))
    env = dict(os.environ)
    if home: env["ELM_HOME"] = home
    if patch: env["T1C4R_FIX_IO"] = "1"
    r = HR.sh(CAP + [os.path.join(w, "prefix", "bin", "fmn"), "make", "src/%s.fmn" % app, "--target=native", "--output=%s.gui" % app, "--id=" + app.lower(),
                     "--cc=" + os.path.join(w, "cc")], env=env, cwd=d)
    return (exe, None) if r.returncode == 0 and os.path.exists(exe) else (None, r.stdout + r.stderr)


def one(exe, case, flav, n, st, sp):
    """one run: what is wrong with it (empty: clean), and its stderr"""
    e = dict(os.environ, FMN_WORKERS=str(n), TSAN_OPTIONS="halt_on_error=0 report_signal_unsafe=0", ASAN_OPTIONS="detect_leaks=%d" % (flav != "rel"))
    for k in ("FMN_TIME", "FMN_WASM_YIELD_STEPS"): e.pop(k, None)
    if st: e["FMN_WASM_YIELD_STEPS"] = st
    r = HR.sh(CAP + ["timeout", "-s", "KILL", "240", exe, sp], env=e)
    bad = [] if r.returncode == 0 else ["exit %d" % r.returncode]
    if re.search(r"Sanitizer|runtime error", r.stderr): bad.append("sanitizer: " + "; ".join(sorted(set(re.findall(r"(?:ERROR|WARNING): \w+Sanitizer: ([^\n(]+)", r.stderr)))))
    if flav != "rel":
        lives = re.findall(r"FMN_STATS: .*? live (\d+)", r.stderr)
        # a failed start leaves its constants (fmn_host.h, Restart): the stops after it report that one number
        rest = [x for x in lives if x != "0"]
        if len(lives) != case["stops"] or (rest and (not case.get("failed") or len(set(rest)) != 1 or lives[-len(rest):] != rest)):
            bad.append("live %s at the %d stops" % (lives, case["stops"]))
    said = [re.sub(r'^port \d+ "?|"$', "", l) for l in r.stdout.splitlines() if re.match(r"port \d+ ", l)]
    said = [l for l in said if not l.startswith(("ready", "started"))]
    if said != case["want"]: bad.append("the program said %s, want %s" % (said, case["want"]))
    if case.get("timed") and "out of time" in r.stdout: bad.append("the loop ran out of time")
    if r.stdout.count("start -> -2") != case.get("failed", 0): bad.append("%d starts failed, want %d" % (r.stdout.count("start -> -2"), case.get("failed", 0)))
    return bad, r.stdout[-1500:] + "\n" + r.stderr[-2500:]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home")
    ap.add_argument("--only"); ap.add_argument("--fixed", action="store_true"); ap.add_argument("--runs", type=int, default=3); ap.add_argument("--keep")
    a = ap.parse_args()
    work = a.keep or tempfile.mkdtemp(prefix="t1c4r-gui-", dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    os.makedirs(work, exist_ok=True)
    tot = dict(ok=0, fail=0, repro=0, notrepro=0, runs=0)

    def line(tag, what, detail=""):
        print("%-15s %s%s" % (tag, what, ("\n    " + detail.replace("\n", "\n    ")) if detail else "")); sys.stdout.flush()

    for case in CASES:
        if a.only and case["name"] not in a.only.split(","): continue
        finding = None if a.fixed else case.get("finding")
        if a.fixed: case = dict(case, patch=False)     # M1 is in: every app is built as it is
        seen = []
        for flav in case["flavours"]:
            exe, why = build(os.path.abspath(a.elm), a.elm_home, work, flav, case["app"], case.get("patch"))
            if exe is None:
                msg = "\n".join(l for l in why.splitlines() if "error" in l or "fmn_io_code" in l)[:600] or why[-600:]
                if finding: seen.append("%s: the build fails: %s" % (flav, msg.strip()))
                else: line("FAIL", "%s build %s" % (case["name"], flav), why[-900:]); tot["fail"] += 1
                continue
            if not case["workers"]:
                if not finding: line("ok", "%s builds (%s)" % (case["name"], flav)); tot["ok"] += 1
                continue
            sp = os.path.join(os.path.dirname(exe), case["name"] + ".txt")
            open(sp, "w").write(case["script"])
            for st in case.get("steps", [""]):
                for n in case["workers"]:
                    wrong, first = 0, ""
                    for i in range(a.runs):
                        bad, err = one(exe, case, flav, n, st, sp)
                        tot["runs"] += 1
                        if bad:
                            wrong += 1
                            if not first:
                                first = "run %d: %s\n%s" % (i + 1, "; ".join(bad), err)
                                open(os.path.join(work, "first-%s-%s-N%d%s.log" % (case["name"], flav, n, "-steps" + st if st else "")), "w").write(first)
                    label = "%s%s %s FMN_WORKERS=%d: %d runs" % (case["name"], " steps=" + st if st else "", flav, n, a.runs)
                    if finding:
                        if wrong: seen.append("%s N=%d: %d of %d runs: %s" % (flav, n, wrong, a.runs, first.splitlines()[0]))
                    elif wrong: line("FAIL", label + ", %d wrong" % wrong, first); tot["fail"] += 1
                    else: line("ok", label); tot["ok"] += 1
        if finding:
            if seen: line("REPRODUCED", "%s [%s] %s" % (case["name"], finding, case["note"]), "\n".join(seen)); tot["repro"] += 1
            else: line("not reproduced", "%s [%s] %s" % (case["name"], finding, case["note"])); tot["notrepro"] += 1
    print("t1c4r gui: %d runs; stress lines %d ok, %d failed; findings reproduced %d, not reproduced %d" % (tot["runs"], tot["ok"], tot["fail"], tot["repro"], tot["notrepro"]))
    if not a.keep: shutil.rmtree(work, ignore_errors=True)
    sys.exit(1 if tot["fail"] else 0)


if __name__ == "__main__":
    main()
