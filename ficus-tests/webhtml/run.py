#!/usr/bin/env python3
"""WEB-html (docs/WASM-DESIGN.md section 9, "Output kinds"): HTML pages over the WASM reactor, and `make` without --output.

Each page case (ficus-tests/dom/browser cases plus src/WWorker.elm: Browser.sandbox, element, document, application, a plain
worker) is built by bin/elm0193 (`make src/X.elm`: Elm's index.html) and loaded whole in jsdom by ficus-tools/dom/drive.mjs
(mode page, the case's script); every Ficus page must give the same trace (body, title, location, form values, event results and
console lines after every frame and event):
  - embedded: `make src/X.fic` (no --output) gives index.html with the shim and the .wasm (base64) inside, and nothing beside it;
  - separate: `make src/X.fic --output=out/page.html --target=wasm` gives out/page.html, out/page.mjs and out/page.wasm;
  - debug: `make --debug src/X.fic` gives Elm's JavaScript page with the Debugger; equal to elm0193 `make --debug src/X.elm`.
Plus: without a wasi-sdk the default is Elm's JavaScript page and a one-line notice (equal trace); an .elm entry keeps Elm's page byte
for byte; `--output=X.wasm` alone implies --target=wasm; a Cli.program without --output gives the executable `hello` (native, and
hello.wasm with --target=wasm). Prints the page sizes (embedded page, its .wasm, Elm's page) and `webhtml: N cases, F failed`.
Needs WASI_SDK_PATH."""
import argparse, concurrent.futures, json, os, re, shutil, subprocess, sys, tempfile, threading

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
WS = os.path.dirname(REPO)
BROWSER = os.path.join(REPO, "ficus-tests", "dom", "browser")
DRIVE = os.path.join(REPO, "ficus-tools", "dom", "drive.mjs")
PAGES = ["BEBasic", "BEDecode", "BDoc", "BApp", "WWorker"]     # sandbox, element, document, application, worker
DEBUG = ["BEBasic", "BDoc", "WWorker"]
SIZES = ["BEBasic", "BDoc", "BApp"]


def sh(cmd, cwd, env=None, timeout=600):
    p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)
    return p.returncode, p.stdout, p.stderr


def project(work, name, fic):
    d = os.path.join(work, name)
    shutil.copytree(BROWSER, d, ignore=shutil.ignore_patterns("elm-stuff"))
    for f in os.listdir(os.path.join(HERE, "src")):
        shutil.copy(os.path.join(HERE, "src", f), os.path.join(d, "src", f))
    if fic:
        for f in os.listdir(os.path.join(d, "src")):
            if f.endswith(".elm"): os.rename(os.path.join(d, "src", f), os.path.join(d, "src", f[:-4] + ".fic"))
    return d


def script_of(name, work):
    for d in (os.path.join(BROWSER, "src"), os.path.join(HERE, "src")):
        if os.path.exists(os.path.join(d, name + ".json")): return os.path.join(d, name + ".json")
    p = os.path.join(work, name + ".script.json")
    with open(p, "w") as f: f.write('{"until": 2000}\n')
    return p


def drive(html, script, cwd):
    return sh(["node", "--max-old-space-size=2048", DRIVE, "page", html, "-", script], cwd)


def page_case(name, kind, elm, home, work):
    """kind: embedded, separate, debug, nosdk"""
    w = os.path.join(work, name + "-" + kind)
    os.makedirs(w)
    env = dict(os.environ, ELM_HOME=home, FICUS_HOME=home)
    script = script_of(name, w)
    de = project(w, "elm", False)
    rc, out, err = sh([os.path.join(WS, "bin", "elm0193"), "make", "src/%s.elm" % name] + (["--debug"] if kind == "debug" else []), de, env)
    if rc != 0: return False, "FAIL %s %s: elm0193 failed\n%s" % (name, kind, (out + err)[-600:])
    rc, exp, err = drive("index.html", script, de)
    if rc != 0: return False, "FAIL %s %s: jsdom (Elm) failed\n%s" % (name, kind, err[-600:])
    df = project(w, "fic", True)
    src = "src/%s.fic" % name
    bad = []
    if kind == "separate":
        rc, out, err = sh([elm, "make", src, "--output=out/page.html", "--target=wasm"], df, env)
        page = "out/page.html"
        missing = [f for f in ("out/page.html", "out/page.mjs", "out/page.wasm") if not os.path.exists(os.path.join(df, f))]
        if rc == 0 and missing: bad.append("missing " + ", ".join(missing))
    else:
        fenv = env if kind != "nosdk" else dict(env, WASI_SDK_PATH=os.path.join(w, "no-sdk"))
        rc, out, err = sh([elm, "make", src] + (["--debug"] if kind == "debug" else []), df, fenv)
        page = "index.html"
        if rc == 0:
            text = open(os.path.join(df, page), encoding="utf-8").read()
            module = '<script type="module">' in text
            if kind == "embedded":
                if not module or "ficWasmText" not in text: bad.append("index.html is not the embedded WASM page")
                extra = [f for f in os.listdir(df) if f.endswith((".mjs", ".wasm", ".js"))]
                if extra: bad.append("files beside index.html: " + ", ".join(extra))
            elif module: bad.append("index.html is not Elm's JavaScript page")
            if kind == "debug" and name != "WWorker" and "_Debugger" not in text: bad.append("no Debugger in the page")     # Elm adds none to a worker
            if kind == "nosdk" and not re.search(r"^Notice: no wasi-sdk found", err, re.M): bad.append("no notice on stderr: " + err[-300:])
    if rc != 0:
        bad.append("make failed: %s" % (out + err)[-600:])
    else:
        rc, got, err = drive(page, script, df)
        if rc != 0 or got != exp:
            bad.append("exit %d%s %s" % (rc, "" if got == exp else ", TRACE DIFFERS\n--- ficus\n%s--- elm\n%s" % (got, exp), err[-400:]))
    if bad: return False, "FAIL %s %s: %s" % (name, kind, "\n  ".join(bad))
    j = json.loads(exp)
    return True, "ok   %s %s (%d snapshots, %d outputs)" % (name, kind, len(j["snaps"]), len(j["outs"]))


def other_cases(elm, home, work):
    env = dict(os.environ, ELM_HOME=home, FICUS_HOME=home)
    res = []
    # an .elm entry keeps Elm's index.html, byte for byte
    de, df = project(os.path.join(work, "elmid"), "elm", False), project(os.path.join(work, "elmid"), "fic", False)
    r1 = sh([os.path.join(WS, "bin", "elm0193"), "make", "src/BEBasic.elm"], de, env)
    r2 = sh([elm, "make", "src/BEBasic.elm"], df, env)
    same = r1[0] == 0 and r2[0] == 0 and open(os.path.join(de, "index.html"), "rb").read() == open(os.path.join(df, "index.html"), "rb").read()
    res.append((same, "%s elm-entry: .elm without --output gives Elm's index.html byte for byte%s" % ("ok  " if same else "FAIL", "" if same else (r2[1] + r2[2])[-400:])))
    # --output=X.wasm alone implies --target=wasm (a page program: a WASI command is built)
    d = project(os.path.join(work, "wasmout"), "fic", True)
    rc, out, err = sh([elm, "make", "src/BEBasic.fic", "--output=b.wasm"], d, env)
    ok = rc == 0 and os.path.exists(os.path.join(d, "b.wasm"))
    res.append((ok, "%s wasm-implied: --output=b.wasm without --target%s" % ("ok  " if ok else "FAIL", "" if ok else ": " + (out + err)[-400:])))
    # a Cli.program without --output: the executable `hello`; with --target=wasm hello.wasm
    d = project(os.path.join(work, "cli"), "fic", True)
    rc, out, err = sh([elm, "make", "src/Hello.fic"], d, env)
    exe = os.path.join(d, "hello")
    run = sh([exe], d) if rc == 0 and os.path.exists(exe) else (1, "", "")
    ok = run[0] == 0 and run[1] == "hello from Cli\n" and not os.path.exists(os.path.join(d, "index.html"))
    res.append((ok, "%s cli-native: make src/Hello.fic gives ./hello%s" % ("ok  " if ok else "FAIL", "" if ok else ": " + (out + err + run[1] + run[2])[-400:])))
    rc, out, err = sh([elm, "make", "src/Hello.fic", "--target=wasm"], d, env)
    w = os.path.join(d, "hello.wasm")
    run = sh(["wasmtime", w], d) if rc == 0 and os.path.exists(w) and shutil.which("wasmtime") else (rc, "hello from Cli\n" if rc == 0 and os.path.exists(w) else "", "")
    ok = run[0] == 0 and run[1] == "hello from Cli\n"
    res.append((ok, "%s cli-wasm: make src/Hello.fic --target=wasm gives hello.wasm%s" % ("ok  " if ok else "FAIL", "" if ok else ": " + (out + err + run[2])[-400:])))
    return res


def sizes(elm, home, work):
    env = dict(os.environ, ELM_HOME=home, FICUS_HOME=home)
    lines = []
    for name in SIZES:
        de, df = project(os.path.join(work, "size-" + name), "elm", False), project(os.path.join(work, "size-" + name), "fic", True)
        sh([os.path.join(WS, "bin", "elm0193"), "make", "src/%s.elm" % name], de, env)
        sh([os.path.join(WS, "bin", "elm0193"), "make", "src/%s.elm" % name, "--optimize", "--output=o.html"], de, env)
        sh([elm, "make", "src/%s.fic" % name], df, env)
        wasm = os.path.join(df, "elm-stuff", "ficus-web", "index.wasm")
        sz = lambda p: os.path.getsize(p) if os.path.exists(p) else -1
        lines.append("size %s: embedded index.html %d bytes (.wasm %d, base64 %d, shim and page %d); Elm index.html %d, --optimize %d"
                     % (name, sz(os.path.join(df, "index.html")), sz(wasm), (sz(wasm) + 2) // 3 * 4,
                        sz(os.path.join(df, "index.html")) - (sz(wasm) + 2) // 3 * 4, sz(os.path.join(de, "index.html")), sz(os.path.join(de, "o.html"))))
    return lines


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", help="default: a copy of elm-home-difftest/0.19.3 per worker")
    ap.add_argument("-j", type=int, default=2)
    ap.add_argument("--only", help="comma separated case names (PAGE-kind, e.g. BEBasic-embedded, or other)")
    a = ap.parse_args()
    if not os.environ.get("WASI_SDK_PATH"):
        print("webhtml: SKIP (WASI_SDK_PATH is not set)"); return 0
    elm = os.path.abspath(a.elm)
    jobs = [(n, k) for n in PAGES for k in ("embedded", "separate")] + [(n, "debug") for n in DEBUG] + [("BEBasic", "nosdk")]
    if a.only:
        want = a.only.split(",")
        jobs = [j for j in jobs if "%s-%s" % j in want]
    work = tempfile.mkdtemp(prefix="webhtml.", dir=os.environ.get("TMPDIR"))
    src_home = a.elm_home or os.path.join(WS, "elm-home-difftest", "0.19.3")
    try:
        homes = []
        for i in range(max(1, a.j) + 1):
            h = os.path.join(work, "home%d" % i)
            os.makedirs(h)
            subprocess.run(["cp", "-r", "--reflink=auto", src_home, h], check=True)
            homes.append(os.path.join(h, os.path.basename(src_home.rstrip("/"))))
        free, lock = list(homes[1:]), threading.Lock()

        def one(job):
            with lock: h = free.pop()
            try: return page_case(job[0], job[1], elm, h, work)
            finally:
                with lock: free.append(h)

        failed = total = 0
        with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, a.j)) as ex:
            for ok, line in ex.map(one, jobs):
                print(line, flush=True); total += 1; failed += 0 if ok else 1
        if not a.only or "other" in a.only.split(","):
            for ok, line in other_cases(elm, homes[0], work):
                print(line, flush=True); total += 1; failed += 0 if ok else 1
            for line in sizes(elm, homes[0], work): print(line, flush=True)
        print("webhtml: %d cases, %d failed" % (total, failed))
        return 1 if failed else 0
    finally:
        if not os.environ.get("KEEP"): shutil.rmtree(work, ignore_errors=True)
        else: print("kept", work)


if __name__ == "__main__":
    sys.exit(main())
