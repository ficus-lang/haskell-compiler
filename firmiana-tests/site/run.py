#!/usr/bin/env python3
"""The gate step `site` (SITE-GATE): the Firmiana website built to WebAssembly by the compiler under test, against Elm 0.19.3's
JavaScript build of the same sources (bin/elm0193, as the website's build-js.sh): the title and DOM text of every route, three
checks by mouse clicks, no console error, and the size of main.wasm (gzip -9 at most 10% over sizes.json). No screenshots.
WASM-SIZE-1: the build is made twice, default and --small, and both are checked; sizes.json holds the sizes without wasm-opt
(a wasm-opt on the machine only makes them smaller).
The website and packages/syntax-highlight are taken from their git repositories at the commits below (git archive), never from
the working copies. The website is not public: no page text is stored in this repository; what the Elm build showed is made at
run time and cached in ${CLAUDE_CODE_TMPDIR:-${TMPDIR:-/tmp}}/firmiana-site-cache, by the pins and browser.js.

  run.py --elm BIN --root DIR --work DIR     DIR holds bin/elm0193, website/, packages/, elm-home-difftest/; SITE_ROOT overrides it
  run.py ... --make-sizes                    write sizes.json from this build (after a new pin; no wasm-opt on PATH)"""
import argparse, functools, hashlib, http.server, json, os, re, shutil, signal, subprocess, sys, tempfile, threading

WEBSITE_COMMIT = "95643f2db245c4055221fd8b704acdb004ee6750"      # SITE-guide
PACKAGES_COMMIT = "7fd39a3e06f93a0db78a09d488406d6803cb400a"     # PKG-home (packages/syntax-highlight)
HERE = os.path.dirname(os.path.abspath(__file__))
SIZES = os.path.join(HERE, "sizes.json")
GROWTH = 1.10


def die(msg):
    print("FAIL " + msg)
    print("site: 1 failed")
    sys.exit(1)


def run(cmd, what, timeout, **kw):
    """the command in its own process group, so that a time-out also ends what it started (Chrome, clang)"""
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True, **kw)
    try:
        out = p.communicate(timeout=timeout)[0].decode("utf-8", "replace")
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
        p.communicate()
        die("%s: no end after %d s" % (what, timeout))
    if p.returncode != 0:
        print(out[-3000:])
        die("%s: exit status %d" % (what, p.returncode))
    return out


def extract(repo, commit, dest):
    os.makedirs(dest)
    tar = dest + ".tar"
    run(["git", "-C", repo, "archive", "--format=tar", "-o", tar, commit], "git archive %s %s" % (os.path.basename(repo), commit), 60)
    run(["tar", "-xf", tar, "-C", dest], "tar", 60)
    os.remove(tar)


def page(src, dest, script):
    """the page of the Elm build with the Firmiana module as its start script (as wasm-trial/build-wasm.sh)"""
    html = open(src, encoding="utf-8").read()
    if script:
        html = re.sub(r'<script src="[^"]*\.js"></script>\n?', "", html)
        start = "<script>Elm.Main.init();</script>"
        if start not in html: die("%s: start script not found" % os.path.basename(src))
        html = html.replace(start, '<script type="module">import { Elm } from "%s"; Elm.Main.init();</script>' % script)
    open(dest, "w", encoding="utf-8").write(html)


def checkout(root, work):
    """the two repositories at their pins and a private package home, under work/"""
    site = os.path.join(work, "website")
    extract(os.path.join(root, "website"), WEBSITE_COMMIT, site)
    extract(os.path.join(root, "packages", "syntax-highlight"), PACKAGES_COMMIT, os.path.join(work, "packages", "syntax-highlight"))
    home = os.path.join(work, "home")
    os.makedirs(home)
    run(["cp", "-r", "--reflink=auto", os.path.join(root, "elm-home-difftest", "0.19.3"), home], "package home", 300)
    env = dict(os.environ, ELM_HOME=os.path.join(home, "0.19.3"), FIRMIANA_HOME=os.path.join(home, "0.19.3"))
    run(["sh", "tools/bounce-source.sh"], "tools/bounce-source.sh", 60, cwd=site)
    return site, env


def build(elm, site, env, js, more=()):
    """js: Elm's JavaScript build; else --target=wasm --optimize and `more`. The layout of the website's build-js.sh / build.sh."""
    out = os.path.join(site, "out")
    os.makedirs(os.path.join(out, "examples"))
    shutil.copytree(os.path.join(site, "assets"), os.path.join(out, "assets"))
    ext, flags = ("js", ["--optimize"]) if js else ("mjs", ["--target=wasm", "--optimize"] + list(more))
    for cwd, name in ((site, "main"), (os.path.join(site, "examples", "bounce"), os.path.join("examples", "bounce"))):
        run([elm, "make", "src/Main.elm"] + flags + ["--output=%s/%s.%s" % (out, name, ext)], "make " + name, 900, cwd=cwd, env=env)
    page(os.path.join(site, "index.html"), os.path.join(out, "index.html"), None if js else "/main.mjs")
    page(os.path.join(site, "examples", "bounce", "bounce.html"), os.path.join(out, "examples", "bounce.html"),
         None if js else "./bounce.mjs")
    return out


class Handler(http.server.SimpleHTTPRequestHandler):
    """the website's serve.py: index.html for paths that are not files (not under /assets/)"""
    extensions_map = dict(http.server.SimpleHTTPRequestHandler.extensions_map,
                          **{".mjs": "text/javascript", ".wasm": "application/wasm"})

    def log_message(self, *args):
        pass

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def send_head(self):
        if not os.path.isfile(self.translate_path(self.path)) and not self.path.startswith("/assets/"):
            self.path = "/index.html"
        return super().send_head()


def browse(out, work):
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory=out))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    shots = os.path.join(work, "browser")
    os.makedirs(shots)
    try:
        said = run(["node", os.path.join(HERE, "browser.js"), shots, "http://localhost:%d" % server.server_address[1]], "browser", 600)
    finally:
        server.shutdown()
    sys.stdout.write(said)
    return json.load(open(os.path.join(shots, "run.json"), encoding="utf-8"))


def errors_of(got):
    errors = [(r["route"], e) for r in got["routes"] for e in r["errors"]]
    return errors + [("clicks", e) for e in got["interactionErrors"]]


def reference(root, work):
    """what the Elm JavaScript build shows (browser.js's run.json): from the cache, else built now"""
    driver = hashlib.sha256(open(os.path.join(HERE, "browser.js"), "rb").read()).hexdigest()[:8]
    cache = os.path.join(os.environ.get("CLAUDE_CODE_TMPDIR") or tempfile.gettempdir(), "firmiana-site-cache")
    path = os.path.join(cache, "%s-%s-%s.json" % (WEBSITE_COMMIT[:8], PACKAGES_COMMIT[:8], driver))
    try:
        got = json.load(open(path, encoding="utf-8"))
        print("site: Elm reference from the cache (%s)" % os.path.basename(path))
        return got
    except (OSError, ValueError):
        pass
    js = os.path.join(work, "js")
    site, env = checkout(root, js)
    got = browse(build(os.path.join(root, "bin", "elm0193"), site, env, js=True), js)
    if errors_of(got):
        for where, e in errors_of(got):
            print("FAIL console error in the Elm build, %s: %s" % (where, " ".join(e.split())[:300]))
        die("no Elm reference")
    os.makedirs(cache, exist_ok=True)
    with open("%s.%d" % (path, os.getpid()), "w", encoding="utf-8") as f:
        json.dump(got, f)
    os.replace("%s.%d" % (path, os.getpid()), path)
    print("site: Elm reference built (%s)" % os.path.basename(path))
    return got


def sizes(wasm):
    if not os.path.isfile(wasm): die("%s was not written" % os.path.basename(wasm))
    packed = subprocess.run(["gzip", "-9", "-n", "-c", wasm], stdout=subprocess.PIPE, check=True).stdout
    return {"raw": os.path.getsize(wasm), "gzip": len(packed)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--root", required=True)
    ap.add_argument("--work", required=True)
    ap.add_argument("--make-sizes", action="store_true")
    a = ap.parse_args()
    root = os.path.abspath(os.environ.get("SITE_ROOT") or a.root)
    if not (os.path.isdir(os.path.join(root, "website")) and os.path.isdir(os.path.join(root, "packages", "syntax-highlight"))):
        print("site: skipped (website not present)")
        return 0
    if not (shutil.which("node") and shutil.which("google-chrome")):
        print("site: SKIP (node or google-chrome not found)")
        return 0
    if not os.environ.get("WASI_SDK_PATH"):
        print("site: SKIP (WASI_SDK_PATH is not set)")
        return 0

    work = os.path.abspath(a.work)
    shutil.rmtree(work, ignore_errors=True)
    want = reference(root, work)
    if a.make_sizes and (shutil.which("wasm-opt") or os.environ.get("FIRMIANA_WASM_OPT")):
        die("--make-sizes: take wasm-opt off PATH and unset FIRMIANA_WASM_OPT first")
    failed, same, routes, stored = 0, 0, 0, {}

    def fail(msg):
        nonlocal failed
        failed += 1
        print("FAIL " + msg)

    try:
        stored = json.load(open(SIZES, encoding="utf-8"))
    except (OSError, ValueError):
        if not a.make_sizes: die("sizes.json is missing")

    for mode, more in (("", []), (" --small", ["--small"])):
        wasm = os.path.join(work, "wasm" + mode.replace(" --", "-"))
        site, env = checkout(root, wasm)
        out = build(os.path.abspath(a.elm), site, env, js=False, more=more)
        got = browse(out, wasm)
        routes += len(got["routes"])

        for where, e in errors_of(got):
            fail("console error%s, %s: %s" % (mode, where, " ".join(e.split())[:300]))

        for w, r in zip(want["routes"], got["routes"]):
            if r["text"] == w["text"]:
                same += 1
                continue
            a_lines, b_lines = w["text"].splitlines(), r["text"].splitlines()
            k = next((i for i, (x, y) in enumerate(zip(a_lines, b_lines)) if x != y), min(len(a_lines), len(b_lines)))
            fail("%s%s: DOM text differs at line %d: Elm %r, Firmiana %r" % (r["route"], mode, k + 1,
                 (a_lines[k:k + 1] or ["<end>"])[0][:200], (b_lines[k:k + 1] or ["<end>"])[0][:200]))
        for key in sorted(want["interactions"]):
            if got["interactions"].get(key) != want["interactions"][key]:
                fail("click check %s%s: Elm %r, Firmiana %r" % (key, mode, want["interactions"][key], got["interactions"].get(key)))

        for name in ("main.wasm", os.path.join("examples", "bounce.wasm")):
            key = os.path.basename(name) + mode
            now = sizes(os.path.join(out, name))
            if a.make_sizes:
                stored[key] = now
            old = stored.get(key)
            if old is None:
                fail("sizes.json has no %s" % key)
                continue
            limit = int(old["gzip"] * GROWTH)
            print("site: %s raw %d, gzip %d (stored: raw %d, gzip %d; gzip limit %d)"
                  % (key, now["raw"], now["gzip"], old["raw"], old["gzip"], limit))
            if now["gzip"] > limit:
                fail("%s: gzipped %d bytes is more than 10%% over the stored %d" % (key, now["gzip"], old["gzip"]))

    if a.make_sizes:
        with open(SIZES, "w", encoding="utf-8") as f:
            json.dump(stored, f, indent=1)
            f.write("\n")
    print("site: %d routes, %d same, %d failed" % (routes, same, failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
