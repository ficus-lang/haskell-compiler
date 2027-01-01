#!/usr/bin/env python3
"""WEB-html (docs/WASM-DESIGN.md section 9, "Output kinds"): HTML pages over the WASM reactor, and `make` without --output.

Each page case (firmiana-tests/dom/browser cases plus src/WWorker.elm: Browser.sandbox, element, document, application, a plain
worker) is built by bin/elm0193 (`make src/X.elm`: Elm's index.html) and loaded whole in jsdom by firmiana-tools/dom/drive.mjs
(mode page, the case's script); every Firmiana page must give the same trace (body, title, location, form values, event results and
console lines after every frame and event):
  - embedded: `make src/X.fmn` (no --output) gives index.html with the shim and the .wasm (base64) inside, and nothing beside it;
  - separate: `make src/X.fmn --output=out/page.html --target=wasm` gives out/page.html, out/page.mjs and out/page.wasm;
  - debug: `make --debug src/X.fmn` gives Elm's JavaScript page with the Debugger; equal to elm0193 `make --debug src/X.elm`;
  - clihelper: X.fmn imports Cli for a definition main does not reach: main's type (not the import) decides, so still the page;
  - elmwasm: the .elm entry itself, `make src/X.elm --output=index.html --target=wasm` (separate files): the WASM page;
  - elmwasm-embedded: `make src/X.elm --target=wasm` (no --output): the embedded WASM page;
  - inflate (WEB-size2): the embedded page run without DecompressionStream, so that its own inflater unpacks the .wasm.
  - debug-* (INTEG-43): --debug with --target=wasm, the JavaScript page with --output=NAME.html and the WebAssembly page without, each with its
    notice on stderr; no notice with --report=json or without --target.
Also (WEB-size2): unpack.mjs, runtime/fmn_wasm_unpack.js against node's zlib; the shim of a page without elm/http has no fmnHttp part.
Plus: without a wasi-sdk the default is Elm's JavaScript page and a one-line notice (equal trace); an .elm entry keeps Elm's page byte
for byte; `--output=X.wasm` alone implies --target=wasm; a Cli.program (by main's type) without --output gives the executable
`Hello` in the current directory (native; Hello.wasm with --target=wasm; native also without a wasi-sdk and with --debug, after a
JavaScript build), two Cli entries are an error asking for --output, and a directory named Hello stops it with a clear error. Prints the page sizes (embedded page, its .wasm, Elm's page) and `webhtml: N cases, F failed`.
host-* (GUI-R2, GUI-R3a): WHost.fmn calls Firmiana.Host.call in both WASM pages and in the JavaScript page, answered by a firmianaHosts of the
page (drive.mjs "hosts") and NoHost without one; NoHost under wasmtime.
Needs WASI_SDK_PATH."""
import argparse, concurrent.futures, gzip, json, os, re, shutil, subprocess, sys, tempfile, threading

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import jsid_diff      # noqa: E402     COMPAT-3

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
WS = os.path.dirname(REPO)
BROWSER = os.path.join(REPO, "firmiana-tests", "dom", "browser")
DRIVE = os.path.join(REPO, "firmiana-tools", "dom", "drive.mjs")
PAGES = ["BEBasic", "BEDecode", "BDoc", "BApp", "WWorker"]     # sandbox, element, document, application, worker
DEBUG = ["BEBasic", "BDoc", "WWorker"]
ELMWASM = ["BEBasic", "BApp"]
INFLATE = ["BEBasic", "BEDecode", "BApp"]
SIZES = ["BEBasic", "BDoc", "BApp"]


CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
# compiled test programs run with a memory cap (systemd-run --user --scope, when there is one), so a runaway cannot take the machine
CAP = [CAPPED, "--user", "--scope", "--quiet", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]


def sh(cmd, cwd, env=None, timeout=600):
    p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)
    return p.returncode, p.stdout, p.stderr


def project(work, name, fmn):
    d = os.path.join(work, name)
    shutil.copytree(BROWSER, d, ignore=shutil.ignore_patterns("elm-stuff"))
    for f in os.listdir(os.path.join(HERE, "src")):
        shutil.copy(os.path.join(HERE, "src", f), os.path.join(d, "src", f))
    if fmn:
        for f in os.listdir(os.path.join(d, "src")):
            if f.endswith(".elm"): os.rename(os.path.join(d, "src", f), os.path.join(d, "src", f[:-4] + ".fmn"))
    return d


def script_of(name, work):
    for d in (os.path.join(BROWSER, "src"), os.path.join(HERE, "src")):
        if os.path.exists(os.path.join(d, name + ".json")): return os.path.join(d, name + ".json")
    p = os.path.join(work, name + ".script.json")
    with open(p, "w") as f: f.write('{"until": 2000}\n')
    return p


def drive(html, script, cwd):
    return sh(CAP + ["node", "--max-old-space-size=2048", DRIVE, "page", html, "-", script], cwd)


def page_case(name, kind, elm, home, work):
    """kind: embedded, separate, debug, nosdk"""
    w = os.path.join(work, name + "-" + kind)
    os.makedirs(w)
    env = dict(os.environ, ELM_HOME=home, FIRMIANA_HOME=home)
    script = script_of(name, w)
    de = project(w, "elm", False)
    rc, out, err = sh([os.path.join(WS, "bin", "elm0193"), "make", "src/%s.elm" % name] + (["--debug"] if kind == "debug" else []), de, env)
    if rc != 0: return False, "FAIL %s %s: elm0193 failed\n%s" % (name, kind, (out + err)[-600:])
    rc, exp, err = drive("index.html", script, de)
    if rc != 0: return False, "FAIL %s %s: jsdom (Elm) failed\n%s" % (name, kind, err[-600:])
    df = project(w, "fmn", not kind.startswith("elmwasm"))
    src = "src/%s.%s" % (name, "elm" if kind.startswith("elmwasm") else "fmn")
    if kind == "clihelper":      # Cli imported for a definition that main does not reach
        with open(os.path.join(df, src)) as f: text = f.read()
        text = re.sub(r"^(import .*)$", r"import Cli\n\1", text, count=1, flags=re.M) + "\n\nunusedExit =\n    Cli.exit 3\n"
        with open(os.path.join(df, src), "w") as f: f.write(text)
    bad = []
    if kind in ("separate", "elmwasm"):
        page = "out/page.html" if kind == "separate" else "index.html"
        rc, out, err = sh([elm, "make", src, "--output=" + page, "--target=wasm"], df, env)
        base = page[:-len(".html")]
        missing = [f for f in (page, base + ".mjs", base + ".wasm") if not os.path.exists(os.path.join(df, f))]
        if rc == 0 and missing: bad.append("missing " + ", ".join(missing))
    else:
        fenv = env if kind != "nosdk" else dict(env, WASI_SDK_PATH=os.path.join(w, "no-sdk"))
        if kind == "inflate":
            with open(script) as f: j = json.load(f)
            j["noDecompressionStream"] = True
            nods = os.path.join(w, "inflate.json")
            with open(nods, "w") as f: json.dump(j, f)
            script = nods
        rc, out, err = sh([elm, "make", src] + (["--debug"] if kind == "debug" else []) + (["--target=wasm"] if kind == "elmwasm-embedded" else []), df, fenv)
        page = "index.html"
        if rc == 0:
            text = open(os.path.join(df, page), encoding="utf-8").read()
            module = '<script type="module">' in text
            if kind in ("embedded", "inflate", "clihelper", "elmwasm-embedded"):
                if not module or "fmnWasmText" not in text: bad.append("index.html is not the embedded WASM page")
                if "function fmnHttp(" in text: bad.append("the shim part of elm/http in a page without elm/http")
                extra = [f for f in os.listdir(df) if f.endswith((".mjs", ".wasm", ".js"))]
                if extra: bad.append("files beside index.html: " + ", ".join(extra))
            elif module: bad.append("index.html is not Elm's JavaScript page")
            if kind == "debug" and name != "WWorker" and "_Debugger" not in text: bad.append("no Debugger in the page")     # Elm adds none to a worker
            if kind == "nosdk" and not re.search(r"^Notice: no usable wasi-sdk at WASI_SDK_PATH", err, re.M): bad.append("no notice on stderr: " + err[-300:])
    if rc != 0:
        bad.append("make failed: %s" % (out + err)[-600:])
    else:
        rc, got, err = drive(page, script, df)
        if rc != 0 or got != exp:
            bad.append("exit %d%s %s" % (rc, "" if got == exp else ", TRACE DIFFERS\n--- fmn\n%s--- elm\n%s" % (got, exp), err[-400:]))
    if bad: return False, "FAIL %s %s: %s" % (name, kind, "\n  ".join(bad))
    j = json.loads(exp)
    return True, "ok   %s %s (%d snapshots, %d outputs)" % (name, kind, len(j["snaps"]), len(j["outs"]))


def other_cases(elm, home, work):
    env = dict(os.environ, ELM_HOME=home, FIRMIANA_HOME=home)
    res = []
    # an .elm entry keeps Elm's index.html, byte for byte
    de, df = project(os.path.join(work, "elmid"), "elm", False), project(os.path.join(work, "elmid"), "fmn", False)
    r1 = sh([os.path.join(WS, "bin", "elm0193"), "make", "src/BEBasic.elm"], de, env)
    r2 = sh([elm, "make", "src/BEBasic.elm"], df, env)
    ja, jb = os.path.join(de, "index.html"), os.path.join(df, "index.html")     # COMPAT-3: or a difference of jsid-expect.txt
    same = r1[0] == 0 and r2[0] == 0 and (open(ja, "rb").read() == open(jb, "rb").read() or bool(jsid_diff.reason("webhtml/BEBasic", "dev", ja, jb)))
    res.append((same, "%s elm-entry: .elm without --output gives Elm's index.html byte for byte (or as jsid-expect.txt lists)%s" % ("ok  " if same else "FAIL", "" if same else (r2[1] + r2[2])[-400:])))
    # --output=X.wasm alone implies --target=wasm (a page program: a WASI command is built)
    d = project(os.path.join(work, "wasmout"), "fmn", True)
    rc, out, err = sh([elm, "make", "src/BEBasic.fmn", "--output=b.wasm"], d, env)
    ok = rc == 0 and os.path.exists(os.path.join(d, "b.wasm"))
    res.append((ok, "%s wasm-implied: --output=b.wasm without --target%s" % ("ok  " if ok else "FAIL", "" if ok else ": " + (out + err)[-400:])))
    # a Cli.program (main's type) without --output: the executable Hello in the current directory
    def cli(tag, args, extra_env=None, expect="Hello", mkdir=None, error=None, run=True):
        d = project(os.path.join(work, "cli-" + tag), "fmn", True)
        if mkdir: os.makedirs(os.path.join(d, mkdir))
        rc, out, err = sh([elm, "make"] + args, d, dict(env, **(extra_env or {})))
        text = out + err
        if error is not None:
            ok = rc != 0 and error in text and not os.path.exists(os.path.join(d, "index.html"))
        else:
            exe = os.path.join(d, expect)
            if not run: r = (0, "hello from Cli\n", "") if rc == 0 and os.path.isfile(exe) else (1, "", "")
            elif expect.endswith(".wasm"): r = sh(CAP + ["wasmtime", exe], d) if rc == 0 and os.path.isfile(exe) else (1, "", "")
            else: r = sh(CAP + [exe], d) if rc == 0 and os.path.isfile(exe) else (1, "", "")
            ok = (r[0] == 0 and r[1] == "hello from Cli\n" and not os.path.exists(os.path.join(d, "index.html"))
                  and not os.path.exists(os.path.join(d, "elm.js")) and "Notice:" not in text)
            text += r[1] + r[2]
        res.append((ok, "%s cli-%s: make %s%s" % ("ok  " if ok else "FAIL", tag, " ".join(args), "" if ok else ": " + text[-500:])))
    # GUI-R2, GUI-R3a: src/WHost.fmn in the two WASM pages and in Elm's JavaScript page, with the GUI host's firmianaHosts and without it
    answered, refused = '"echo: Ok \\"to hi\\""', '"echo: Err NoHost"'
    def host(tag, args, html):
        d = project(os.path.join(work, "host-" + tag), "fmn", True)
        rc, out, err = sh([elm, "make", "src/WHost.fmn"] + args, d, env)
        for hosts, want in (({"echo": "to "}, answered), ({}, refused)):
            script = os.path.join(d, "host.json")
            with open(script, "w") as f: json.dump({"until": 200, "hosts": hosts} if hosts else {"until": 200}, f)
            r = drive(html, script, d) if rc == 0 else (1, "", out + err)
            ok = r[0] == 0 and want in r[1] and '"other: Err NoHost"' in r[1]
            res.append((ok, "%s host-%s: firmianaHosts %s%s" % ("ok  " if ok else "FAIL", tag, "answers" if hosts else "undefined: NoHost", "" if ok else ": " + (r[1] + r[2])[-500:])))
    host("embedded", [], "index.html")
    host("separate", ["--output=out/page.html", "--target=wasm"], os.path.join("out", "page.html"))
    host("js", ["--output=js.html"], "js.html")
    if shutil.which("wasmtime"):     # a WASM command has no host either
        d = project(os.path.join(work, "host-command"), "fmn", True)
        rc, out, err = sh([elm, "make", "src/WHost.fmn", "--output=w.wasm"], d, env)
        r = sh(CAP + ["wasmtime", "w.wasm"], d) if rc == 0 else (1, "", out + err)
        ok = r[0] == 0 and sorted(r[1].splitlines()) == ["echo: Err NoHost", "other: Err NoHost"]
        res.append((ok, "%s host-command: NoHost under wasmtime%s" % ("ok  " if ok else "FAIL", "" if ok else ": " + (r[1] + r[2])[-500:])))
    cli("native", ["src/Hello.fmn"])
    cli("wasm", ["src/Hello.fmn", "--target=wasm"], expect="Hello.wasm", run=bool(shutil.which("wasmtime")))
    cli("nosdk", ["src/Hello.fmn"], extra_env={"WASI_SDK_PATH": os.path.join(work, "no-sdk")})
    cli("debug", ["src/Hello.fmn", "--debug"])
    cli("debugwasm", ["src/Hello.fmn", "--debug", "--target=wasm"], expect="Hello.wasm", run=bool(shutil.which("wasmtime")))     # INTEG-43: no notice
    # INTEG-43: --debug with --target=wasm says on stderr which page it gives; nothing with --report=json, nor without --target
    script, page = "--debug gives the JavaScript page with the debugger, not WebAssembly.", "this page is WebAssembly, which has no debugger."
    for tag, args, html, want in (("script", ["--output=d.html", "--target=wasm"], "d.html", script), ("page", ["--target=wasm"], "index.html", page),
                                  ("script-json", ["--output=d.html", "--target=wasm", "--report=json"], "d.html", None),
                                  ("page-json", ["--target=wasm", "--report=json"], "index.html", None),
                                  ("no-target", ["--output=d.html"], "d.html", None), ("no-target-json", ["--output=d.html", "--report=json"], "d.html", None)):
        d = project(os.path.join(work, "debug-" + tag), "elm", False)
        rc, out, err = sh([elm, "make", "src/BEBasic.elm", "--debug"] + args, d, env)
        path = os.path.join(d, html)
        text = open(path, encoding="utf-8").read() if os.path.exists(path) else ""
        ok = (rc == 0 and "Notice:" not in out and (err.count("Notice:") == 1 and want in err if want else err == "")
              and ("fmnWasmText" in text, "_Debugger" in text) == (html == "index.html", html == "d.html"))
        res.append((ok, "%s debug-%s: make --debug %s%s" % ("ok  " if ok else "FAIL", tag, " ".join(args), "" if ok else ": exit %d %s" % (rc, (out + err)[-500:]))))
    cli("several", ["src/Hello.fmn", "src/Hello2.fmn"], error="SEVERAL EXECUTABLES")
    cli("dirclash", ["src/Hello.fmn"], mkdir="Hello", error="OUTPUT IS A DIRECTORY")
    # WEB-size2: the page's unpacking of its .wasm against node's zlib, both routes
    rc, out, err = sh(CAP + ["node", os.path.join(HERE, "unpack.mjs"), os.path.join(REPO, "runtime", "fmn_wasm_unpack.js")], work)
    res.append((rc == 0, "%s unpack: %s" % ("ok  " if rc == 0 else "FAIL", (out + err).strip()[-600:])))
    return res


def sizes(elm, home, work):
    env = dict(os.environ, ELM_HOME=home, FIRMIANA_HOME=home)
    lines = []
    for name in SIZES:
        de, df = project(os.path.join(work, "size-" + name), "elm", False), project(os.path.join(work, "size-" + name), "fmn", True)
        sh([os.path.join(WS, "bin", "elm0193"), "make", "src/%s.elm" % name], de, env)
        sh([os.path.join(WS, "bin", "elm0193"), "make", "src/%s.elm" % name, "--optimize", "--output=o.html"], de, env)
        sh([elm, "make", "src/%s.fmn" % name], df, env)
        wasm = os.path.join(df, "elm-stuff", "firmiana-web", "index.wasm")
        sz = lambda p: os.path.getsize(p) if os.path.exists(p) else -1
        def gz(p):
            if not os.path.exists(p): return -1
            with open(p, "rb") as f: return len(gzip.compress(f.read(), 9, mtime=0))
        page = os.path.join(df, "index.html")
        packed = -1
        if os.path.exists(page):
            with open(page, encoding="utf-8") as f: m = re.search(r'const fmnWasmText = "([^"]*)"', f.read())
            if m: packed = len(m.group(1))
        lines.append("size %s: embedded index.html %d bytes, gzipped %d (.wasm %d, in the page gzipped as base64 %d, shim and page %d); "
                     "Elm index.html %d, --optimize %d, gzipped %d"
                     % (name, sz(page), gz(page), sz(wasm), packed, sz(page) - packed,
                        sz(os.path.join(de, "index.html")), sz(os.path.join(de, "o.html")), gz(os.path.join(de, "o.html"))))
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
    jobs = ([(n, k) for n in PAGES for k in ("embedded", "separate")] + [(n, "debug") for n in DEBUG] + [("BEBasic", "nosdk"), ("BEBasic", "clihelper")] + [(n, "inflate") for n in INFLATE]
            + [(n, k) for n in ELMWASM for k in ("elmwasm", "elmwasm-embedded")])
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
