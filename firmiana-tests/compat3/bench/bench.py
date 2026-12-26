#!/usr/bin/env python3
"""COMPAT-3: the cost of the outside-change check (Firmiana.JsDomPatch, runtime/fmn_wasm_dom_mend.js) in a browser.

BTable: a 1,000-row table updated 1,000 times; BKeyed: a keyed list of 1,000 items reordered 1,000 times. KEYED-JS (the
repairs of keyed and lazy nodes): BReplace, a keyed list with every second item replaced; BLazy, 1,000 changing lazy rows. Each is built by two
compilers (--a the reference, --b the one measured) as JavaScript (--optimize) and WASM, and run in headless Chrome
(page.html: requestAnimationFrame without the 60 Hz wait) on the given cores under nice; the time from init to the program's
`done` port. Runs are interleaved (a and b alternate); the median of --runs per variant, the load average at each run.

usage: bench.py --a BIN --b BIN --elm-home DIR [--runs 7] [--cpus 2,3] [--chrome google-chrome] [--only BTable,js]
"""
import argparse, http.server, json, os, queue, shutil, statistics, subprocess, sys, tempfile, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
ELM_JSON = json.load(open(os.path.join(REPO, "firmiana-tests", "dom", "browser", "elm.json")))
BENCHES = ["BTable", "BKeyed", "BReplace", "BLazy"]
KINDS = ["js", "wasm"]


def build(compiler, bench, kind, d, env):
    os.makedirs(os.path.join(d, "src"), exist_ok=True)
    json.dump(ELM_JSON, open(os.path.join(d, "elm.json"), "w"))
    shutil.copy(os.path.join(HERE, bench + ".elm"), os.path.join(d, "src"))
    args = ["--optimize", "--output=PROGRAM.js"] if kind == "js" else ["--output=PROGRAM.mjs", "--target=wasm"]
    p = subprocess.run([compiler, "make", "src/%s.elm" % bench, *args], cwd=d, env=env, capture_output=True, text=True)
    if p.returncode: sys.exit("build %s %s %s: %s" % (compiler, bench, kind, (p.stdout + p.stderr)[-1500:]))
    page = open(os.path.join(HERE, "page.html")).read()
    if kind == "wasm":
        page = page.replace('<script src="PROGRAM.js"></script>\n', "")
        if not os.path.exists(os.path.join(d, "PROGRAM.wasm")): sys.exit("build %s %s: no PROGRAM.wasm" % (compiler, bench))
    open(os.path.join(d, "index.html"), "w").write(page)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--a", required=True); ap.add_argument("--b", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--runs", type=int, default=7); ap.add_argument("--cpus", default="2,3")
    ap.add_argument("--chrome", default="google-chrome"); ap.add_argument("--only")
    a = ap.parse_args()
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home)); env.pop("FIRMIANA_HOME", None)
    tmp = tempfile.mkdtemp(prefix="compat3-bench-", dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    variants = []
    for bench in BENCHES:
        for kind in KINDS:
            if a.only and not set(a.only.split(",")) & {bench, kind}: continue
            for side, comp in (("a", a.a), ("b", a.b)):
                d = os.path.join(tmp, "%s-%s-%s" % (bench, kind, side))
                build(os.path.abspath(comp), bench, kind, d, env)
                variants.append((bench, kind, side, d))
    results = queue.Queue()

    class H(http.server.SimpleHTTPRequestHandler):
        def __init__(self, *args, **kw): super().__init__(*args, directory=tmp, **kw)
        def log_message(self, *args): pass
        def end_headers(self):
            self.send_header("Cache-Control", "no-store"); super().end_headers()
        def do_POST(self):
            n = int(self.headers.get("Content-Length", 0)); results.put(self.rfile.read(n).decode())
            self.send_response(204); self.end_headers()
    H.extensions_map = dict(H.extensions_map, **{".mjs": "text/javascript", ".wasm": "application/wasm"})
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    port = srv.server_address[1]
    times = {(b, k, s): [] for b, k, s, _ in variants}
    loads = []
    for r in range(a.runs):
        order = variants if r % 2 == 0 else [v for pair in zip(variants[1::2], variants[0::2]) for v in pair]
        for bench, kind, side, d in order:
            loads.append(open("/proc/loadavg").read().split()[0])
            url = "http://127.0.0.1:%d/%s/index.html?kind=%s&module=%s" % (port, os.path.basename(d), kind, bench)
            prof = tempfile.mkdtemp(dir=tmp)
            p = subprocess.Popen(["taskset", "-c", a.cpus, "nice", "-n", "10", a.chrome, "--headless=new", "--disable-gpu",
                                  "--no-first-run", "--no-default-browser-check", "--user-data-dir=" + prof, url],
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try: text = results.get(timeout=300)
            except queue.Empty: text = "timeout"
            p.terminate(); p.wait(); shutil.rmtree(prof, ignore_errors=True)
            if not text[:1].isdigit() or text.split()[1] != "1000": sys.exit("run %s %s %s: %s" % (bench, kind, side, text))
            times[(bench, kind, side)].append(float(text.split()[0]))
            print("run %d %s %s %s: %.1f ms (load %s)" % (r + 1, bench, kind, side, times[(bench, kind, side)][-1], loads[-1]), flush=True)
    srv.shutdown()
    print("load average (1 min) at the runs: min %s, max %s" % (min(loads), max(loads)))
    for bench in BENCHES:
        for kind in KINDS:
            if (bench, kind, "a") not in times: continue
            ma, mb = statistics.median(times[(bench, kind, "a")]), statistics.median(times[(bench, kind, "b")])
            print("%s %s: a %.1f ms, b %.1f ms (median of %d), b/a %+.2f%%" % (bench, kind, ma, mb, a.runs, 100 * (mb / ma - 1)))
    shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
