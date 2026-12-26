"""T1c-4 (docs/T1C-REFRESH.md section 6; docs/notes/T1C-4.md): Concurrent's processes on worker threads in a native .gui. mt/src/GwApp.fmn
is built as ffi_cases.py builds (driver.c as the stub host), once with ASan+UBSan and once with ThreadSanitizer, and run on the real
clock (FMN_TIME would put every process on one thread) with FMN_WORKERS=0, 1 and 4. The program's outputs equal the FMN_WORKERS=0 run.
  GwWork   processes compute, call the user's C (checked: on the program thread), ask Browser.Dom, sleep; 200 messages from four
           processes reach update. No thread before the first spawn, N after it, 0 after the stop. Also with FMN_WASM_YIELD_STEPS=1 (every
           call is sliced: items wait for fmn_rx_continue) and with a call budget of 1 ms
  GwStop   the host stops the program while every worker is in a long step, then starts it again: the second run works as the first;
           and while processes call the C, ask the DOM and sleep for ever
  GwPark   the host answers a decode (-4) late: the workers go on meanwhile, nothing is lost; and a stop during the park
  GwKill   two calls of the C (one of an asynchronous extern task) wait in one batch behind a slow call (`slicepoll on`: the host lets the
           workers' items in while a slice has left work queued); their processes are killed from a worker during the slow call: neither
           call starts once the killer has seen Killed. Also with FMN_WASM_YIELD_STEPS=1.
           GwKillOne: the same with a host that lets the items in after the slices (they run one by one)
The program takes a flags record and prints from its processes (Console), T1c-4 review M1.
Every run: exit 0, no sanitizer report, FMN_STATS live 0 at every stop."""
import os, re, shutil

import ffi_cases

HERE = os.path.dirname(os.path.abspath(__file__))
FLAV = {"asan": ffi_cases.SAN, "tsan": ["-g", "-fsanitize=thread", "-DFMN_STATS"]}
START = 'start 1 {"name":"gw","scale":7} http://localhost/\nframe\ndom on\n'          # "ready 5"
WORK = "send go 1\nloop greedy 60000\nsend go 2\nloop greedy 60000\nframe\n"
MISS = '{"\\u0000":[[],null,null]}'
KEY = '{"\\u0000":[[],null,null],"key":"a"}'
CASES = [
    ("GwWork", ["", "1"], "threads\n" + START + "threads\n" + WORK + "threads\nstop\nthreads\n", ["0", "0", "N", "0"]),
    ("GwBudget", [""], "threads\n" + START + WORK.replace("send go 2", "budget 1\nsend go 2") + "stop\nthreads\n", ["0", "0"]),
    ("GwStop", [""], "threads\n" + START + "send go 3\nloop greedy 60\nthreads\nstop\nthreads\n" + START + WORK + "stop\nthreads\n"
     + START + "send go 4\nloop greedy 300\nstop\nthreads\n" + START + WORK + "stop\nthreads\n", ["0", "N", "0", "0", "0", "0"]),
    ("GwPark", [""], START + "send go 2\nglobhold keydown 1 " + MISS + "\nnap 200\nanswer " + KEY + "\nloop greedy 60000\nsend go 1\nloop greedy 60000\n"
     + "send go 2\nglobhold keydown 1 " + MISS + "\nnap 100\nstop\n", []),
    ("GwKillOne", [""], START + "send go 5\nloop greedy 60000\nstop\n", []),
    ("GwKill", ["", "1"], START + "slicepoll on\nsend go 5\nloop greedy 60000\nstop\n", []),
]


def outs(text, case):
    """what the program said, per run; GwStop: the scenes that are stopped may or may not have answered"""
    ls = [l for l in text.splitlines() if re.match(r'port \d+ ', l) or l.startswith(("stop", "answer"))]
    if case == "GwPark":       # the key and the messages of the workers race
        ls = sorted(set(ls[:-1])) + ls[-1:]      # (a set: the scene during which the program stops says some of its lines)
    if case.startswith("GwKill"): ls = [re.sub(r" seen \d+", "", l) for l in ls]
    return [l for l in ls if not re.search(r'started [34]"', l)] if case == "GwStop" else ls


def run_cases(elm, home, work, sh, cap):
    res = []
    for flav, san in FLAV.items():
        w = os.path.join(work, "mt-" + flav)
        os.makedirs(w)
        pre, why = ffi_cases.prefix(elm, w, sh, san)
        if pre is None:
            res.append((False, "FAIL mt %s: %s" % (flav, why))); continue
        d = os.path.join(w, "mt")
        shutil.copytree(os.path.join(HERE, "mt"), d, ignore=shutil.ignore_patterns("elm-stuff"))
        import json
        p = os.path.join(d, "elm.json")
        m = json.load(open(p))
        m["firmiana"] = {"c-ffi": {"sources": ["c/gw.c"], "include-dirs": [ffi_cases.RUNTIME], "cflags": []}}
        json.dump(m, open(p, "w"))
        env = dict(os.environ)
        if home: env["ELM_HOME"] = home
        r = sh(cap + [os.path.join(pre, "bin", "fmn"), "make", "src/GwApp.fmn", "--target=native", "--output=GwApp.gui", "--id=gwapp", "--cc=" + os.path.join(w, "cc")], env=env, cwd=d)
        if r.returncode != 0:
            res.append((False, "FAIL mt %s: build: %s" % (flav, (r.stdout + r.stderr)[-900:]))); continue
        for name, steps, text, want_threads in CASES:
            sp = os.path.join(d, name + ".txt")
            open(sp, "w").write(text)
            for st in steps:
                ref = None
                for n in (0, 1, 4):
                    e = dict(os.environ, FMN_WORKERS=str(n), TSAN_OPTIONS="halt_on_error=0 report_signal_unsafe=0")
                    for k in ("FMN_TIME", "FMN_WASM_YIELD_STEPS"): e.pop(k, None)
                    if st: e["FMN_WASM_YIELD_STEPS"] = st
                    r = sh(cap + ["timeout", "-s", "KILL", "240", os.path.join(d, "GwApp.gui"), sp], env=e)
                    bad = [] if r.returncode == 0 else ["exit %d" % r.returncode]
                    if re.search(r"Sanitizer|runtime error", r.stderr): bad.append("sanitizer report")
                    lives = re.findall(r"FMN_STATS: .*? live (\d+)", r.stderr)
                    if len(lives) != text.count("stop\n") or any(x != "0" for x in lives): bad.append("live %s" % lives)
                    if "out of time" in r.stdout and name != "GwStop": bad.append("the loop ran out of time")
                    got = outs(r.stdout, name)
                    if ref is None: ref = got
                    if got != ref or (name not in ("GwStop", "GwKill", "GwKillOne") and sum("sum" in l for l in got) < 2): bad.append("outputs %s, FMN_WORKERS=0: %s" % (got, ref))
                    printed = re.findall(r"^process (\d)$", r.stdout, re.M)            # Console.print on the workers, once each
                    if sorted(printed) != sorted("123456" * text.count("send go 1\n")): bad.append("printed %s" % printed)
                    if "ignored id" in r.stdout: bad.append("a call with an unknown id lost the -3")
                    if name.startswith("GwKill"):
                        kl = re.findall(r"kill late (\d+) seen (\d+)", r.stdout)
                        if kl != [("0", "1" if n else "0")]: bad.append("kill (late, seen) %s" % kl)
                    th = re.findall(r"^threads (-?\d+)", r.stdout, re.M)
                    if flav == "tsan" and n: th = [str(int(x) - 1) if i >= want_threads.index("N") else x for i, x in enumerate(th)] if "N" in want_threads else want_threads   # TSan's own thread, from the first pthread_create on
                    if th != [x.replace("N", str(n)) for x in want_threads]: bad.append("threads %s, want %s" % (th, want_threads))
                    sl = re.search(r"rx: parks (\d+) slices (\d+)", r.stderr)
                    label = "%s%s %s FMN_WORKERS=%d" % (name, " steps=" + st if st else "", flav, n)
                    if os.environ.get("KEEPLOG"): open(os.path.join(os.environ["KEEPLOG"], re.sub(r"[ =]", "-", label) + ".log"), "w").write(r.stdout + "\n----\n" + r.stderr)
                    res.append((not bad, "ok %s (%s slices)" % (label, sl.group(2)) if not bad else "FAIL %s: %s\n%s" % (label, "; ".join(bad), r.stderr[:1800])))
    return res


if __name__ == "__main__":     # these cases alone: mt_cases.py --elm BIN [--elm-home DIR]
    import argparse, sys, tempfile
    sys.path.insert(0, HERE)
    import run as R
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home")
    a = ap.parse_args()
    w = tempfile.mkdtemp(prefix="hostrx-mt-")
    try:
        lines = run_cases(os.path.abspath(a.elm), a.elm_home, w, R.sh, R.CAP)
    finally:
        shutil.rmtree(w, ignore_errors=True)
    for ok, line in lines: print(line)
    print("hostrx mt: %d cases, %d failed" % (len(lines), sum(1 for ok, _ in lines if not ok)))
    sys.exit(1 if any(not ok for ok, _ in lines) else 0)
