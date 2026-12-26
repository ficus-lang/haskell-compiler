"""GUI-R4e (GUI planner rev 560): C FFI in a native .gui. The programs of ffi/ are built with `make --target=native --output=X.gui`
from a scratch prefix (bin/fmn = the compiler under test; share/firmiana/gui-native = runtime/fmn_host.h, link.txt and a stub
libfmngui.a, which is driver.c: its `pack` copies the linked program, so X.gui is the driver with the program), with ASan+UBSan and
FMN_STATS through --cc, and run with FMN_TIME on the driver's scripts (`loop`: the host's main loop over the watches).
  - RxAsync (item 1, item 4): an asynchronous extern task (no longer refused) whose thread completes after 150 ms of real time, racing
    a 10 ms timer. loop hold (the host keeps fmn_rx_holds(), fmn_host.h): "slow 42" before "slept", as fmn_loop.h's FMN_TIME rule
    says. loop greedy (a host that ticks at once): "slept" first. Both: no call lasts as long as the thread (rx: maxcall_ms): the
    reactor never waits in poll inside a call (the planner's reading of Loop.patchSched: not so, its waits are in fmn_sched_run,
    which the reactor never calls); what the host lacked was fmn_rx_holds.
  - RxPost (items 2, 3): synchronous extern tasks only; the shim calls fmn_post from a thread and watches a pipe with fmn_ffi_watch
    (the watch hook, fmn_rx_ready, fmn_ffi_unwatch at the end): the lines in order after "posted".
  - RxConsole (item 1): Console reads stay refused ("NOT IN A NATIVE GUI APP").
Every run: exit 0, no sanitizer report, FMN_STATS live 0, output equal to expected/NAME.txt."""
import os, re, shutil, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
RUNTIME = os.path.join(REPO, "runtime")
SAN = ["-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_STATS"]
SLOW_MS = 150


def prefix(elm, work, sh, san=SAN):
    """the scratch prefix with the stub gui-native; None, or the reason it could not be made"""
    pre = os.path.join(work, "prefix")
    nat = os.path.join(pre, "share", "firmiana", "gui-native")
    os.makedirs(os.path.join(pre, "bin"))
    os.makedirs(nat)
    try:
        os.link(os.path.realpath(elm), os.path.join(pre, "bin", "fmn"))   # <bin>/../share is found from the executable's path
    except OSError:
        shutil.copy2(elm, os.path.join(pre, "bin", "fmn"))
    shutil.copy(os.path.join(RUNTIME, "fmn_host.h"), nat)
    with open(os.path.join(nat, "link.txt"), "w") as f:
        f.write("{dir}/libfmngui.a -lm -lpthread\n")
    obj = os.path.join(work, "driver.o")
    r = sh(["gcc", "-std=c99", "-O1", "-fPIE"] + san + ["-I" + RUNTIME, "-c", os.path.join(HERE, "driver.c"), "-o", obj])   # GUI-R4h: the app links -pie
    if r.returncode == 0:
        r = sh(["ar", "rcs", os.path.join(nat, "libfmngui.a"), obj])
    if r.returncode != 0:
        return None, "stub library: " + r.stderr[-400:]
    cc = os.path.join(work, "cc")
    with open(cc, "w") as f:
        f.write("#!/bin/sh\nexec gcc %s \"$@\"\n" % " ".join(san))
    os.chmod(cc, 0o755)
    return pre, None


def project(work):
    d = os.path.join(work, "ffi")
    shutil.copytree(os.path.join(HERE, "ffi"), d, ignore=shutil.ignore_patterns("elm-stuff"))
    import json
    p = os.path.join(d, "elm.json")
    with open(p) as f:
        m = json.load(f)
    m["firmiana"] = {"c-ffi": {"sources": ["c/rx_ffi.c"], "include-dirs": [RUNTIME], "cflags": []}}
    with open(p, "w") as f:
        json.dump(m, f, indent=4)
    return d


def run_cases(elm, home, work, sh, run, clean, cap):
    """[(ok, line)]"""
    res = []
    pre, why = prefix(elm, work, sh)
    if pre is None:
        return [(False, "FAIL R4e: " + why)]
    d = project(work)
    env = dict(os.environ)
    if home:
        env["ELM_HOME"] = home
    firmiana = os.path.join(pre, "bin", "fmn")
    cc = os.path.join(work, "cc")

    def build(name):
        return sh(cap + [firmiana, "make", "src/%s.fmn" % name, "--target=native", "--output=%s.gui" % name, "--id=" + name.lower(),
                         "--cc=" + cc], env=env, cwd=d)

    def expected(name):
        p = os.path.join(HERE, "expected", name + ".txt")
        if not os.path.exists(p):
            return None
        with open(p) as f:
            return f.read()

    def bless(name, out):      # HOSTRX_BLESS=1: write expected/NAME.txt from this run (review it before committing)
        if os.environ.get("HOSTRX_BLESS") == "1":
            with open(os.path.join(HERE, "expected", name + ".txt"), "w") as f:
                f.write(out)

    def maxcall(err):
        m = re.search(r"rx: maxcall_ms ([0-9.]+)", err)
        return float(m.group(1)) if m else None

    r = build("RxAsync")
    for script, want in (("RxAsync", "RxAsync"), ("RxAsyncGreedy", "RxAsyncGreedy")):
        if r.returncode != 0:
            res.append((False, "FAIL %s: build: %s" % (script, (r.stdout + r.stderr)[-600:])))
            continue
        rc, out, err = run(os.path.join(d, "RxAsync.gui"), os.path.join(d, "src", script + ".txt"), "")
        bad = clean(rc, err)
        bless(want, out)
        if out != expected(want):
            bad.append("output differs from expected/%s.txt:\n%s" % (want, out))
        mc = maxcall(err)
        if mc is None or mc >= SLOW_MS / 2:
            bad.append("a call lasted %s ms (the thread takes %d: a reactor call must not wait for it)" % (mc, SLOW_MS))
        res.append((not bad, ("ok %s (longest call %.1f ms)" % (script, mc)) if not bad else "FAIL %s (longest call %s ms): %s" % (script, mc, "; ".join(bad))))
    r = build("RxPost")
    if r.returncode != 0:
        res.append((False, "FAIL RxPost: build: %s" % "\n".join(l for l in (r.stdout + r.stderr).splitlines() if "undefined" in l or "error" in l)[-1500:]))
    else:
        rc, out, err = run(os.path.join(d, "RxPost.gui"), os.path.join(d, "src", "RxPost.txt"), "")
        bad = clean(rc, err)
        bless("RxPost", out)
        if out != expected("RxPost"):
            bad.append("output differs from expected/RxPost.txt:\n%s" % out)
        if "rx: watch fd" not in err or "rx: unwatch" not in err:
            bad.append("no watch and unwatch of the shim's pipe")
        res.append((not bad, "ok RxPost (fmn_post, fmn_ffi_watch)" if not bad else "FAIL RxPost: %s" % "; ".join(bad)))
    r = build("RxConsole")
    out = r.stdout + r.stderr
    ok = r.returncode != 0 and "NOT IN A NATIVE GUI APP" in out and "reads from the console" in out
    res.append((ok, "ok RxConsole (refused)" if ok else "FAIL RxConsole: not refused as expected: %s" % out[-400:]))
    return res


if __name__ == "__main__":     # the GUI-R4e cases alone: ffi_cases.py --elm BIN [--elm-home DIR]
    import argparse, sys, tempfile
    sys.path.insert(0, HERE)
    import run as R
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home")
    a = ap.parse_args()
    w = tempfile.mkdtemp(prefix="hostrx-r4e-")
    try:
        lines = run_cases(os.path.abspath(a.elm), a.elm_home, w, R.sh, R.run, R.clean, R.CAP)
    finally:
        shutil.rmtree(w, ignore_errors=True)
    for ok, line in lines:
        print(line)
    print("hostrx r4e: %d cases, %d failed" % (len(lines), sum(1 for ok, _ in lines if not ok)))
    sys.exit(1 if any(not ok for ok, _ in lines) else 0)
