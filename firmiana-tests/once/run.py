#!/usr/bin/env python3
"""ONCE-1 (docs/notes/COMPAT-ONCE.md, ONCE-a and ONCE-c): a value that a let or a module binds is evaluated once in Elm; here it has one
instance per type that it is used at. What Debug.log prints must not show it: later instances are evaluated with Debug.log silent
(Firmiana.Mono.Once), the worker's functions are specialized while the lets around the worker are open (Spec.WorkerWindow), and top level
values start in Elm's order when several of them can log (Spec.ElmOrder).

cases/*.elm, *.fmn: one module each. expected/NAME.out (--golden): Elm 0.19.3's JavaScript under node (Debug.log lines), then the line
`done` of Firmiana's static view; for a .fmn file the JavaScript that this compiler makes. KNOWN: differences from Elm that stay until
ONCE-b, with the lines that Firmiana prints; a KNOWN case that equals Elm fails the step (take it off the list). INT: the lines with the
range of Int.
CRASH: programs that end in Debug.todo after some lines.

Legs: the four of firmiana-tests/destruct (--rc gcc -O2 without a warning, --rc gcc ASan + UBSan with 0 live objects, --no-rc gcc -O2,
--no-rc clang ASan + UBSan) and --rc --target=wasm under wasmtime. MT: a case with Concurrent.spawn, also with FMN_WORKERS=4 and, with
ThreadSanitizer, no report.

pages/*.elm: Browser.sandbox, element, document and application with logged lets in main, over three updates: the trace (DOM and console)
of the WASM page equals the trace of Elm's page (firmiana-tools/dom/drive.mjs; needs WASI_SDK_PATH).

quiet: a program without Debug.log has no counter in its C (`fmn_hushed +=`).

usage: run.py --elm BIN --elm-home DIR [--ref ELM0193] [--golden] [--only a,b]
"""
import argparse, importlib.util, json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("destruct_run", os.path.join(HERE, "..", "destruct", "run.py"))
destruct = importlib.util.module_from_spec(spec); spec.loader.exec_module(destruct)
CAP, LEGS, RT, WS, Run, clean = destruct.CAP, destruct.LEGS, destruct.RT, destruct.WS, destruct.Run, destruct.clean
DRIVE = os.path.join(REPO, "firmiana-tools", "dom", "drive.mjs")
KNOWN = {"E7": ("", 1),              # `==` on two instances of one function: stops, "Trying to use `(==)` on functions" (Elm: the same function, True)
         "E8": ('r0: (False,"nan")\ndone\n', 0)}     # two instances of a list with NaN (Elm: the same list, True)
# the instance at Int computes with 64 bit integers (a decision of its own, not one of evaluation): 2 ^ 70 is 0, 2 ^ -1 is 0
INT = {"Big": ("rhs: 1.1805916207174113e+21\nflt: 1.1805916207174113e+21\nint: 0\ndone\n", 0),
       "Num": ("mid: (9007199254740995,9007199254740992)\nhalf: (2,1)\nbig: (2,1.1805916207174113e+21)\ndone\n", 0)}
CRASH = ["Crash"]
MT = ["Mt"]
CASES = sorted(os.listdir(os.path.join(HERE, "cases")))
PAGES = sorted(f[:-4] for f in os.listdir(os.path.join(HERE, "pages")))
PAGE_JSON = json.load(open(os.path.join(HERE, "..", "compat", "cases", "wrapapp", "elm.json")))
CLICK = {"class": "MouseEvent"}
SCRIPT = {"until": 400, "url": "https://example.com/start", "events": [[t, "click", "button", CLICK] for t in (50, 100, 150)]}


def sh(cmd, d, env): return subprocess.run(CAP + cmd, cwd=d, env=env, capture_output=True, text=True)


def project(d, case, elm_json=destruct.ELM_JSON, where="cases", suffix=None):
    os.makedirs(os.path.join(d, "src"), exist_ok=True)
    with open(os.path.join(d, "elm.json"), "w") as f: json.dump(elm_json, f)
    main = "src/Main" + (suffix or os.path.splitext(case)[1])
    shutil.copy(os.path.join(HERE, where, case), os.path.join(d, main))
    return main


def is_worker(case):
    with open(os.path.join(HERE, "cases", case)) as f: return "Platform.worker" in f.read()


def golden(a, t, env, tmp, case):
    name = os.path.splitext(case)[0]; d = os.path.join(tmp, "golden-" + name); main = project(d, case)
    p = sh([a.elm if case.endswith(".fmn") else a.ref, "make", main, "--output=x.js"], d, env)
    if p.returncode: t.fail("golden %s: %s" % (case, (p.stdout + p.stderr)[-1500:])); return
    r = sh(["node", "-e", "require('./x.js')" + (".Elm.Main.init()" if is_worker(case) else "")], d, env)
    if (r.returncode != 0) != (name in CRASH): t.fail("golden %s: node: %s" % (case, r.stderr[-600:])); return
    with open(os.path.join(HERE, "expected", name + ".out"), "w") as f: f.write(clean(r.stdout) + ("" if is_worker(case) or name in CRASH else "done\n"))
    t.good("golden %s written" % case)


def check(t, tag, name, r, want, live):
    got, code = clean(r.stdout), 1 if name in CRASH else 0
    listed = KNOWN.get(name) or INT.get(name)
    if listed:
        if (got, r.returncode) == (want, code): t.fail("%s: equals Elm now: take it off KNOWN" % tag); return
        want, code = listed
    if r.returncode != code: t.fail("%s: exit %d: %s" % (tag, r.returncode, r.stderr[:600]))
    elif got != want: t.fail("%s: output differs:\n--- got\n%s--- want\n%s" % (tag, got, want))
    elif live and code == 0 and not any(l.startswith("FMN_STATS:") and " live 0 " in l for l in r.stderr.splitlines()):
        t.fail("%s: not 0 live objects at the end: %s" % (tag, r.stderr[-300:]))
    else: t.good(tag)


def program(a, t, env, tmp, case):
    name = os.path.splitext(case)[0]
    with open(os.path.join(HERE, "expected", name + ".out")) as f: want = f.read()
    d = os.path.join(tmp, name); main = project(d, case)
    made = {}
    for out, flags in (("rc.c", ["--rc"]), ("no-rc.c", ["--no-rc"])) + ((("rc.wasm", ["--rc", "--target=wasm"]),) if a.wasm and name not in MT else ()):
        p = sh([a.elm, "make", main, "--output=" + out, *flags], d, env)
        made[out] = p.returncode == 0
        if p.returncode: t.fail("%s %s: compiler: %s" % (name, out, (p.stdout + p.stderr)[-900:]))
    legs = [(*leg, "san" if "-g" in leg[2] else "") for leg in LEGS]
    if name in MT: legs += [(*LEGS[0][:3], {"FMN_WORKERS": "4"}, "workers"), ("rc", "gcc", ["-O1", "-g", "-fsanitize=thread", "-w"], {"FMN_WORKERS": "4"}, "tsan")]
    for i, (mode, cc, flags, extra, kind) in enumerate(legs):
        if not made[mode + ".c"]: continue
        tag = " ".join(("%s --%s %s %s" % (name, mode, cc, kind)).split()); exe = os.path.join(d, "x%d" % i)
        if name in MT: flags = [f for f in flags if f != "-pedantic" and not f.startswith("-W")] + ["-w"]
        b = sh([cc, "-std=gnu99", "-ffp-contract=off", *flags, "-I", RT, mode + ".c", "-o", exe, "-lm", "-lpthread"], d, env)
        if b.returncode or ("-Wall" in flags and b.stderr): t.fail("%s: C compiler: %s" % (tag, b.stderr[-600:])); continue
        check(t, tag, name, sh([exe], d, dict(env, **extra)), want, "-DFMN_STATS" in flags)
    if made.get("rc.wasm"): check(t, name + " --rc wasm", name, sh([os.environ.get("WASMTIME", "wasmtime"), "run", "rc.wasm"], d, env), want, False)


def page(a, t, env, tmp, name):
    traces = []
    for who, binary, suffix in (("elm", a.ref, ".elm"), ("firmiana", a.elm, ".fmn")):
        d = os.path.join(tmp, "page-%s-%s" % (name, who)); main = project(d, name + ".elm", PAGE_JSON, "pages", suffix)
        p = sh([binary, "make", main, "--output=index.html"], d, env)
        if p.returncode: t.fail("page %s: %s: %s" % (name, who, (p.stdout + p.stderr)[-900:])); return
        with open(os.path.join(d, "script.json"), "w") as f: json.dump(SCRIPT, f)
        r = sh(["node", "--max-old-space-size=2048", DRIVE, "page", "index.html", "-", "script.json"], d, env)
        if r.returncode: t.fail("page %s: %s: jsdom: %s" % (name, who, r.stderr[-600:])); return
        traces.append(r.stdout)
    if '"upd: ' not in traces[0]: t.fail("page %s: no update in Elm's trace: %s" % (name, traces[0][:900]))
    elif traces[0] != traces[1]: t.fail("page %s: the trace differs:\n--- fmn\n%s\n--- elm\n%s" % (name, traces[1][:1500], traces[0][:1500]))
    else: t.good("page " + name)


def quiet(a, t, env, tmp):
    for tag, logged in (("with", True), ("without", False)):
        d = os.path.join(tmp, "quiet-" + tag); main = project(d, "Ord.elm")
        with open(os.path.join(d, main)) as f: text = f.read()
        if not logged:
            with open(os.path.join(d, main), "w") as f: f.write(text.replace("Debug.log", "quiet") + '\n\nquiet : String -> a -> a\nquiet _ x =\n    x\n')
        p = sh([a.elm, "make", main, "--output=x.c", "--rc"], d, env)
        if p.returncode: t.fail("quiet %s: compiler: %s" % (tag, (p.stdout + p.stderr)[-900:])); continue
        with open(os.path.join(d, "x.c")) as f: found = "fmn_hushed += " in f.read()
        if found != logged: t.fail("quiet %s Debug.log: the counter is %s" % (tag, "there" if found else "missing"))
        else: t.good("quiet %s Debug.log" % tag)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--ref", default=os.path.join(WS, "bin", "elm0193"))
    ap.add_argument("--golden", action="store_true"); ap.add_argument("--only")
    a = ap.parse_args()
    a.elm, a.ref = os.path.abspath(a.elm), os.path.abspath(a.ref)
    a.wasm = bool(os.environ.get("WASI_SDK_PATH"))
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home)); env.pop("FIRMIANA_HOME", None)
    want = a.only.split(",") if a.only else None
    cases = [c for c in CASES if not want or os.path.splitext(c)[0] in want]
    pages = [] if a.golden or not a.wasm else [p for p in PAGES if not want or p in want]
    if not a.wasm and not a.golden: print("once: WASI_SDK_PATH is not set: no WASM legs, no pages")
    t = Run()
    with tempfile.TemporaryDirectory(prefix="once-", dir=os.environ.get("TMPDIR")) as tmp:
        for case in cases: (golden if a.golden else program)(a, t, env, tmp, case)
        for p in pages: page(a, t, env, tmp, p)
        if not a.golden and (not want or "quiet" in want): quiet(a, t, env, tmp)
    print("once: %d cases, %d pages, %d known differences, %d ok, %d failures" % (len(cases), len(pages), len([c for c in cases if os.path.splitext(c)[0] in KNOWN]), t.ok, t.bad))
    return 1 if t.bad or not (cases or pages or want) else 0


if __name__ == "__main__":
    sys.exit(main())
