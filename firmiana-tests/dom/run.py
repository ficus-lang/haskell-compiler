#!/usr/bin/env python3
"""DOM-a (docs/DOM-DESIGN.md, docs/WASM-DESIGN.md section 7): the differential harness of static views.

Each case is a module src/Dom*.elm of this project whose `main : Html msg` is a static view (no events run, no subscriptions).
  - Elm: bin/elm0193 make --optimize, then firmiana-tools/dom/render.js runs it in jsdom (pinned) and prints document.body.innerHTML;
    that is the expected output (the C runtime follows an --optimize build: a refused javascript: URI becomes "").
  - C: the Firmiana compiler makes the C of the same module; --no-rc (gcc -O2, address space capped at 4 GB) and --rc (gcc -O1,
    ASan+UBSan, FMN_STATS, FMN_NO_POOL, ASan's RSS limit 4 GB) print toHtml of main; both must equal the expected output (or expected/NAME.html where C prints the state of form controls, which innerHTML lacks), the
    counted run must end with 0 live objects and no sanitizer report.
  - WASM (with WASI_SDK_PATH): make --output=X.wasm run under wasmtime (default engine stack), and the --rc C built for wasm32 with
    -DFMN_STATS -DFMN_DROP_ALL (the layout check of every live object, then nothing alive): stdout equal, `0 objects checked, 0 bad`.
DOM-b: the browser programs of browser/src/B*.elm (Browser.sandbox, Browser.element; a script B*.json beside each, else
{"until": 2000}). DOM-c: the BE* cases run scripted events (drive.mjs "events"): the event results and the values of the form
controls are part of the output. A case's native --rc run replays the WASM run's host calls (FMN_EVENT_TRACE,
FMN_DOM_EVENTS: the decoders, taggers and sends under ASan+UBSan; at least one must find its handler). DOM-d: programs with effects
too (the event loop runs each traced call before the first timer due after it), with global events, frames and URL calls. firmiana-tools/dom/drive.mjs runs a build in jsdom on a fake clock (timers, intervals, animation frames) and prints
body.innerHTML after init and after every frame that changed it, and the outgoing port values:
  - Elm: bin/elm0193 make --optimize, driven; that is the expected output.
  - WASM (needs WASI_SDK_PATH): make --output=x.mjs (the reactor and the shim), driven by the same script: equal output. The
    reactor unit again at -O1 with -DFMN_STATS -DFMN_DROP_ALL, driven, then app.stop(): equal output, nothing alive.
  - C: make --output=x.c --rc, gcc ASan+UBSan, FMN_TIME=0 (virtual clock), FMN_DOM_TRACE=1: every update draws (diff and patch
    buffer natively), exit 0, live 0, no sanitizer report.
  elm0193 and Firmiana build in separate copies of the project: they must not share elm-stuff (o.dat holds the kernels' text).
DOM-d: Browser.document and Browser.application (BDoc, BApp: title and location are in every snapshot; links, navigation commands and
history steps), Browser.Events (BGKeys, BGWin: document and window listeners whose decoders grow the event's snapshot; BGAnim: animation
frames), Browser.Dom (BDom: every call, NotFound for each that takes an id), and the refusal of Browser.Events in a worker.
KEYED-1: keyed/ (keyed.py there): random keyed lists with many duplicate keys, and the smallest programs that Elm draws wrongly: the
page is the view's after every update and equals Elm's wherever Elm's is, in WebAssembly (needs WASI_SDK_PATH) and in JavaScript
(KEYED-JS: dev, --optimize; KProto: the key __proto__); native replay, 0 live.
FLAGS-DOC: flags.py: the flags of Browser.document and Browser.application, by type and by how main reaches them, right, wrong and absent,
in JavaScript, WebAssembly and natively.
Usage: run.py --elm BIN [--elm-home DIR] [-j N] [--only A,B] [--no-wasm] [-v]
Prints one line per case and `dom: N cases, F failed`."""
import argparse, concurrent.futures, os, re, resource, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
WS = os.path.dirname(REPO)
RENDER = os.path.join(REPO, "firmiana-tools", "dom", "render.js")
STACK = 8388608                                  # terminal/src/Wasm.hs stackSize
SAN = ["-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g"]
CAP = 4 << 30


DRIVE = os.path.join(REPO, "firmiana-tools", "dom", "drive.mjs")
BROWSER = os.path.join(HERE, "browser")
sys.path.insert(0, os.path.join(HERE, "keyed"))
import keyed      # noqa: E402
import flags as flagcases      # noqa: E402


def cases():
    return sorted(f[:-4] for f in os.listdir(os.path.join(HERE, "src")) if f.startswith("Dom") and f.endswith(".elm"))


def browser_cases():
    return sorted(f[:-4] for f in os.listdir(os.path.join(BROWSER, "src")) if f.startswith("B") and f.endswith(".elm"))


def sh(cmd, cwd, env=None, timeout=300, cap=False, input_=None):
    pre = (lambda: resource.setrlimit(resource.RLIMIT_AS, (CAP, CAP))) if cap else None
    try:
        p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, timeout=timeout, preexec_fn=pre)
        return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"


def cc():
    # a native compiler: the user's PATH may put wasi-sdk's clang first
    return "gcc"


def run_case(name, elm, home, work, wasm, verbose):
    d = os.path.join(work, name)
    shutil.copytree(HERE, d, ignore=shutil.ignore_patterns("elm-stuff", "run.py", "__pycache__"))
    env = dict(os.environ, ELM_HOME=home)
    src = "src/%s.elm" % name
    bad = []
    rc, out, err = sh([os.path.join(WS, "bin", "elm0193"), "make", src, "--optimize", "--output=e.js"], d, env)
    if rc != 0:
        return False, "%s: elm0193 failed\n%s" % (name, (out + err)[-600:])
    rc, exp, err = sh(["node", RENDER, "e.js", name], d)
    if rc != 0:
        return False, "%s: jsdom failed\n%s" % (name, err[-600:])
    golden = os.path.join(HERE, "expected", name + ".html")     # rev 383: C also prints the live state of form controls
    if os.path.exists(golden): exp = open(golden, encoding="utf-8").read()
    for mode in ("--no-rc", "--rc"):
        rc, out, err = sh([elm, "make", src, "--output=x%s.c" % mode, mode], d, env)
        if rc != 0:
            bad.append("%s make failed: %s" % (mode, (out + err)[-600:]))
            continue
        exe = os.path.join(d, "x" + mode)
        flags = ["-std=c99", "-ffp-contract=off", "-w"] + (["-O2"] if mode == "--no-rc" else ["-O1", "-DFMN_STATS", "-DFMN_NO_POOL"] + SAN)
        rc, out, err = sh([cc()] + flags + ["x%s.c" % mode, "-o", exe, "-lm"], d)
        if rc != 0:
            bad.append("%s cc failed: %s" % (mode, err[-600:]))
            continue
        renv = dict(os.environ, ASAN_OPTIONS="hard_rss_limit_mb=4096")
        rc, out, err = sh([exe], d, env=renv, timeout=120, cap=(mode == "--no-rc"))
        if rc != 0: bad.append("%s exit %d" % (mode, rc))
        if out != exp: bad.append("%s OUTPUT DIFFERS\n--- C\n%s--- jsdom\n%s" % (mode, out, exp))
        if mode == "--rc" and " live 0 " not in err: bad.append("--rc live objects: " + err.strip()[-300:])
        if "runtime error" in err or "AddressSanitizer" in err: bad.append("%s sanitizer report: %s" % (mode, err[-600:]))
    if wasm:
        sdk = os.environ["WASI_SDK_PATH"]
        rc, out, err = sh([elm, "make", src, "--output=x.wasm"], d, env)
        if rc != 0:
            bad.append("wasm make failed: %s" % (out + err)[-600:])
        else:
            rc, out, err = sh([os.environ.get("WASMTIME", "wasmtime"), "run", "x.wasm"], d, timeout=120)
            if rc != 0 or out != exp: bad.append("wasmtime: exit %d%s" % (rc, "" if out == exp else ", OUTPUT DIFFERS\n--- wasm\n" + out))
        if os.path.exists(os.path.join(d, "x--rc.c")):
            rc, out, err = sh([os.path.join(sdk, "bin", "clang"), "--target=wasm32-wasip1", "--sysroot=" + os.path.join(sdk, "share", "wasi-sysroot"),
                               "-std=c99", "-ffp-contract=off", "-O1", "-w", "-DFMN_NO_BIG_STACK", "-DFMN_STATS", "-DFMN_DROP_ALL",
                               "-Wl,--stack-first", "-Wl,-z,stack-size=%d" % STACK, "x--rc.c", "-o", "xs.wasm", "-lm"], d)
            if rc != 0:
                bad.append("wasm32 counted build failed: %s" % err[-600:])
            else:
                rc, out, err = sh([os.environ.get("WASMTIME", "wasmtime"), "run", "xs.wasm"], d, timeout=120)
                if rc != 0 or out != exp: bad.append("wasmtime counted: exit %d%s" % (rc, "" if out == exp else ", OUTPUT DIFFERS"))
                if not re.search(r"^FMN_DROP_ALL: 0 objects checked, 0 bad", err, re.M): bad.append("wasmtime counted: " + err.strip()[-300:])
    if bad:
        return False, "FAIL %s: %s" % (name, "\n  ".join(bad))
    return True, "ok   %s%s" % (name, "\n" + exp if verbose else "")


import threading
KINDS, KINDS_LOCK = {}, threading.Lock()      # the native trace's counts over the browser cases: every patch kind must occur


def run_browser_case(name, elm, home, work, wasm, verbose):
    d = os.path.join(work, name)
    for sub in ("elm", "fmn"):
        shutil.copytree(BROWSER, os.path.join(d, sub), ignore=shutil.ignore_patterns("elm-stuff"))
    de, df = os.path.join(d, "elm"), os.path.join(d, "fmn")
    script = os.path.join(BROWSER, "src", name + ".json")
    if not os.path.exists(script):
        script = os.path.join(d, "script.json")
        with open(script, "w") as f: f.write('{"until": 2000}\n')
    flags = None
    import json
    with open(script) as f: sj = json.load(f)
    if "flags" in sj: flags = json.dumps(sj["flags"])
    # R2 #3: "compare": "final" (Elm's own run throws inside a nested draw, so its intermediate snapshots are not the reference): the
    # last snapshot and the outputs must equal Elm's, and the WASM run must have no uncaught error
    final = sj.get("compare") == "final"
    same = (lambda o, e: o == e) if not final else (lambda o, e: o.strip() != "" and (lambda a, b: a["snaps"][-1][1] == b["snaps"][-1][1] and a["outs"] == b["outs"])(json.loads(o), json.loads(e)))
    env = dict(os.environ, ELM_HOME=home)
    src = "src/%s.elm" % name
    node = ["node", "--max-old-space-size=2048", DRIVE]
    bad = []
    rc, out, err = sh([os.path.join(WS, "bin", "elm0193"), "make", src, "--optimize", "--output=e.js"], de, env)
    if rc != 0:
        return False, "FAIL %s: elm0193 failed\n%s" % (name, (out + err)[-600:])
    rc, exp, err = sh(node + ["elm", "e.js", name, script], de)
    if rc != 0:
        return False, "FAIL %s: jsdom (Elm) failed\n%s" % (name, err[-600:])
    if wasm:
        rc, out, err = sh([elm, "make", src, "--output=out/x.mjs"], df, env)
        unit = os.path.join(df, "elm-stuff", "firmiana-native", "x.mjs.reactor.c")
        if rc != 0 or not os.path.exists(unit):
            bad.append("wasm make failed: %s" % (out + err)[-600:])
        else:
            trace = os.path.join(df, "events.txt")
            rc, out, err = sh(node + ["wasm", "out/x.mjs", "out/x.wasm", script], df, env=dict(os.environ, FMN_EVENT_TRACE=trace))
            if final and "Uncaught" in err: bad.append("wasm: an uncaught error: " + err[:600])
            if rc != 0 or not same(out, exp): bad.append("wasm: exit %d%s" % (rc, "" if out == exp else ", OUTPUT DIFFERS\n--- wasm\n%s--- elm\n%s" % (out, exp)) + err[-400:])
            sdk = os.environ["WASI_SDK_PATH"]
            rc, out, err = sh([os.path.join(sdk, "bin", "clang"), "--target=wasm32-wasip1", "--sysroot=" + os.path.join(sdk, "share", "wasi-sysroot"),
                               "-std=c99", "-ffp-contract=off", "-O1", "-w", "-DFMN_NO_BIG_STACK", "-DFMN_STATS", "-DFMN_DROP_ALL", "-mexec-model=reactor",
                               "-Wl,--stack-first", "-Wl,-z,stack-size=%d" % STACK, "-Wl,--max-memory=4294967296", unit, "-o", "out/xs.wasm", "-lm"], df)
            if rc != 0:
                bad.append("wasm32 counted build failed: %s" % err[-600:])
            else:
                rc, out, err = sh(node + ["wasm", "out/x.mjs", "out/xs.wasm", script, "stop"], df)
                if rc != 0 or not same(out, exp): bad.append("wasm counted: exit %d%s" % (rc, "" if out == exp else ", OUTPUT DIFFERS"))
                if not re.search(r"^FMN_DROP_ALL: 0 objects checked, 0 bad", err, re.M) or not re.search(r"^FMN_STATS: allocs \d+ live 0 ", err, re.M):
                    bad.append("wasm counted: " + err.strip()[-300:])
    replayed = ""
    rc, out, err = sh([elm, "make", src, "--output=xr.c", "--rc"], df, env)
    if rc != 0:
        bad.append("--rc make failed: %s" % (out + err)[-600:])
    else:
        rc, out, err = sh([cc(), "-std=c99", "-ffp-contract=off", "-w", "-O1", "-DFMN_STATS", "-DFMN_NO_POOL"] + SAN + ["xr.c", "-o", "xr", "-lm"], df)
        if rc != 0:
            bad.append("--rc cc failed: %s" % err[-600:])
        else:
            renv = dict(os.environ, ASAN_OPTIONS="hard_rss_limit_mb=4096", FMN_TIME="0", FMN_DOM_TRACE="1")
            if flags is not None: renv["FMN_FLAGS"] = flags
            tr = os.path.join(df, "events.txt")
            replay = os.path.exists(tr) and os.path.getsize(tr) > 0          # DOM-d: every program (DOM-c: sandboxes), effects too
            if replay: renv["FMN_DOM_EVENTS"] = tr     # the WASM run's host calls (listeners, frames, popstate, links), replayed
            rc, out, err = sh([os.path.join(df, "xr")], df, env=renv, timeout=120)
            frames = len(re.findall(r"^dom frame ", err, re.M))
            if rc != 0: bad.append("--rc exit %d: %s" % (rc, err[-300:]))
            if frames == 0: bad.append("--rc: no frame drawn")
            if replay:
                m = re.search(r"^dom events: (\d+) replayed, (\d+) skipped", err, re.M)
                if not m or int(m.group(1)) == 0: bad.append("--rc: no event replayed: " + (m.group(0) if m else "no report"))
                else: replayed = "; native replay %s of %d" % (m.group(1), int(m.group(1)) + int(m.group(2)))
            if " live 0 " not in err: bad.append("--rc live objects: " + err.strip()[-300:])
            if "runtime error" in err or "AddressSanitizer" in err: bad.append("--rc sanitizer report: %s" % err[-600:])
            m = re.search(r"^dom kinds: (.*)$", err, re.M)
            if m:
                with KINDS_LOCK:
                    for k, v in re.findall(r"([a-z -]+?) (\d+)", m.group(1).replace(";", "")): KINDS[k.strip()] = KINDS.get(k.strip(), 0) + int(v)
    if bad:
        return False, "FAIL %s: %s" % (name, "\n  ".join(bad))
    n = len(json.loads(exp)["snaps"])
    ne = sum(1 for o in json.loads(exp)["outs"] if o[1] == "event")
    return True, "ok   %s (%d snapshots%s%s)%s" % (name, n, ", %d events" % ne if ne else "", replayed, "\n" + exp if verbose else "")


# DOM-b: modules refused in a browser program (Firmiana.Mono.BrowserProgram.refusals); DOM-c: main through a function of its own
# (wrapperErrors). The texts the report must contain.
REFUSALS = {"RefuseCli": ["A browser program (main is Browser.element) uses `Cli.arguments`"],
            "RefuseCliDoc": ["A browser program (main is Browser.document) uses `Cli.arguments`"],     # INTEG-43: the kind that the program uses
            "RefuseWrap": ["reaches `Browser.element` through `RefuseWrap.app`", "Browser.element { init = init", "no `if` or `case`"],
            "RefuseWorkerEvents": ["uses Browser.Events or Browser.Navigation, which need a page"]}     # DOM-d


def run_refusal(name, elm, home, work):
    d = os.path.join(work, name)
    shutil.copytree(BROWSER, d, ignore=shutil.ignore_patterns("elm-stuff"))
    src = "src/%s.fmn" % name if os.path.exists(os.path.join(d, "src", name + ".fmn")) else "src/%s.elm" % name
    rc, out, err = sh([elm, "make", src, "--output=x.c"], d, dict(os.environ, ELM_HOME=home))
    if rc != 0 and all(t in out + err for t in REFUSALS[name]):
        return True, "ok   %s (refused)" % name
    return False, "FAIL %s: exit %d, expected a refusal naming %s\n%s" % (name, rc, "; ".join(REFUSALS[name]), (out + err)[-600:])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", help="an ELM_HOME with the packages (default: a copy of elm-home-difftest/0.19.3 per worker)")
    ap.add_argument("-j", type=int, default=2)
    ap.add_argument("--only")
    ap.add_argument("--no-wasm", action="store_true")
    ap.add_argument("-v", action="store_true")
    a = ap.parse_args()
    elm = os.path.abspath(a.elm)
    names = cases() + browser_cases() + sorted(REFUSALS) + sorted(keyed.CASES) + sorted(flagcases.CASES)
    if a.only: names = [n for n in names if n in a.only.split(",")]
    wasm = bool(os.environ.get("WASI_SDK_PATH")) and not a.no_wasm
    work = tempfile.mkdtemp(prefix="dom.", dir=os.environ.get("TMPDIR"))
    try:
        homes = []
        for i in range(max(1, a.j)):        # the compilers lock ELM_HOME: one copy per worker
            h = os.path.join(work, "home%d" % i)
            os.makedirs(h)
            subprocess.run(["cp", "-r", "--reflink=auto", a.elm_home or os.path.join(WS, "elm-home-difftest", "0.19.3"), h], check=True)
            homes.append(os.path.join(h, os.path.basename((a.elm_home or os.path.join(WS, "elm-home-difftest", "0.19.3")).rstrip("/"))))
        free = list(homes)
        import threading
        lock = threading.Lock()

        def one(n):
            with lock: h = free.pop()
            try:
                if n in REFUSALS: return run_refusal(n, elm, h, work)
                if n in flagcases.CASES: return flagcases.run_case(n, elm, h, work, wasm)
                if n in keyed.CASES: return keyed.run_case(n, elm, h, work, wasm)
                return (run_browser_case if n in browser_cases() else run_case)(n, elm, h, work, wasm, a.v)
            finally:
                with lock: free.append(h)

        failed = 0
        with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, a.j)) as ex:
            for ok, line in ex.map(one, names):
                print(line, flush=True)
                failed += 0 if ok else 1
        if KINDS:
            print("browser coverage (native, all cases): " + ", ".join("%s %d" % kv for kv in sorted(KINDS.items())))
            missing = [k for k in ("redraw", "facts", "text", "thunk", "tagger", "remove-last", "append", "remove", "reorder", "lazy hit", "miss", "moves") if not KINDS.get(k)]
            if missing and not a.only:
                print("FAIL coverage: no " + ", ".join(missing))
                failed += 1
        print("dom: %d cases, %d failed%s" % (len(names), failed, "" if wasm else " (no wasm: WASI_SDK_PATH unset)"))
        return 1 if failed else 0
    finally:
        if not os.environ.get("KEEP"): shutil.rmtree(work, ignore_errors=True)
        else: print("kept", work)


if __name__ == "__main__":
    sys.exit(main())
