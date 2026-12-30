#!/usr/bin/env python3
"""PG-3 (docs/notes/PG-3.md): a client of `fmn playground` that attacks and uses its server.

  pg_client.py --firmiana BIN [--home DIR] [--quick] [--wine]     (BIN: a name in bin/ or a path; --wine: BIN is fmn.exe, run by wine)

Each server runs with --no-browser on a fresh folder under TMPDIR, with FIRMIANA_HOME a fresh copy of elm-home-difftest/0.19.3 (or --home)
and no network. Checks: the token (missing, wrong, prefix only), Host (another name, none), Origin and Authorization on POST, methods,
the files of the page, paths that leave src/ (.., absolute, backslash, drive, symbolic links), save with its base (new, stale, outside
change: 409 and the file kept), history, delete, compile (a program, an error report, a bad request), a body over 8 MB, a port in use,
the time limit (the child is killed) and the memory limit. PG-3b: requests answered while a 20 s compile runs, a newer compile
cancelling it (one child at a time; the children go with the server), the closing save (a text that is on disk already), two
source directories (and one outside the folder, compiled only), more token checks. --quick: start, compile, save (for Wine).
Prints ok/FAIL lines and `playground: N checks, M failed`; exit 1 on a failure.
"""
import argparse, http.client, json, os, re, shutil, socket, subprocess, sys, tempfile, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
W = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))     # the workspace
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--"]

checks = failed = 0


def check(name, ok, detail=""):
    global checks, failed
    checks += 1
    if ok:
        print("ok   " + name)
    else:
        failed += 1
        print("FAIL " + name + (("\n     " + str(detail)[:1500]) if detail != "" else ""))
    sys.stdout.flush()


class Server:
    def __init__(self, cmd, folder, env, extra=()):
        self.p = subprocess.Popen(CAP + ["timeout", "600"] + cmd + ["playground", folder, "--no-browser"] + list(extra),
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, text=True, errors="replace")
        self.lines = []
        self.url = None
        until = time.time() + 60
        while time.time() < until:
            line = self.p.stdout.readline()
            if not line: break
            self.lines.append(line)
            m = re.search(r"http://127\.0\.0\.1:(\d+)/([0-9a-f]+)/", line)
            if m:
                self.url, self.port, self.token = m.group(0), int(m.group(1)), m.group(2)
                break
        threading.Thread(target=lambda: [None for _ in self.p.stdout], daemon=True).start()

    def raw(self, method, path, headers=None, body=None, host=None):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=120)
        return self.on(c, method, path, headers, body, host)

    def on(self, c, method, path, headers=None, body=None, host=None):
        c.putrequest(method, path, skip_host=True, skip_accept_encoding=True)
        h = {"Host": host if host is not None else "127.0.0.1:%d" % self.port}
        h.update(headers or {})
        for k, v in h.items():
            if v is not None: c.putheader(k, v)
        data = body.encode() if isinstance(body, str) else body
        if data is not None: c.putheader("Content-Length", str(len(data)))
        c.endheaders(data)
        r = c.getresponse()
        out = (r.status, dict((k.lower(), v) for k, v in r.getheaders()), r.read())
        c.close()
        return out

    def get(self, rest, **kw):
        return self.raw("GET", "/" + self.token + "/" + rest, **kw)

    def api(self, name, obj, origin="default", auth="default", raw=None):
        h = {"Content-Type": "application/json",
             "Origin": "http://127.0.0.1:%d" % self.port if origin == "default" else origin,
             "Authorization": "Bearer " + self.token if auth == "default" else auth}
        status, headers, body = self.raw("POST", "/" + self.token + "/api/" + name, h, raw if raw is not None else json.dumps(obj))
        try: d = json.loads(body)
        except Exception: d = None
        return status, d, body

    def stop(self):
        if self.p.poll() is None:
            self.p.terminate()
            try: self.p.wait(10)
            except subprocess.TimeoutExpired: self.p.kill(); self.p.wait()


def compile_children(build):
    """processes whose command line has __playground-compile and whose folder is `build` (Linux /proc)"""
    found = []
    for pid in os.listdir("/proc"):
        if not pid.isdigit(): continue
        try:
            cmd = open("/proc/%s/cmdline" % pid, "rb").read()
            if b"__playground-compile" in cmd and os.path.realpath("/proc/%s/cwd" % pid) == os.path.realpath(build): found.append(pid)
        except OSError:
            pass
    return found



def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--firmiana", required=True)
    ap.add_argument("--home", default=None)
    ap.add_argument("--quick", action="store_true")
    ap.add_argument("--wine", action="store_true")
    a = ap.parse_args()
    exe = a.firmiana if os.sep in a.firmiana else os.path.join(W, "bin", a.firmiana)
    exe = os.path.abspath(exe)
    cmd = (["wine", exe] if a.wine else [exe])
    work = tempfile.mkdtemp(prefix="pg3client.", dir=os.environ.get("TMPDIR"))
    home = os.path.join(work, "home")
    shutil.copytree(a.home or os.path.join(W, "elm-home-difftest", "0.19.3"), home, symlinks=True)
    env = dict(os.environ, FIRMIANA_HOME=home, https_proxy="http://127.0.0.1:9", http_proxy="http://127.0.0.1:9")
    env.pop("ELM_HOME", None)
    if a.wine: env["WINEDEBUG"] = "-all"
    try:
        run(a, cmd, work, env)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print("playground: %d checks, %d failed" % (checks, failed))
    sys.exit(1 if failed else 0)


def run(a, cmd, work, env):
    folder = os.path.join(work, "pg")
    s = Server(cmd, folder, env)
    try:
        check("start: prints the URL", s.url is not None, "".join(s.lines))
        if s.url is None: return
        check("start: a 32 hex digit token", len(s.token) == 32)
        check("start: elm.json and src/Main.elm made", os.path.isfile(os.path.join(folder, "elm.json")) and os.path.isfile(os.path.join(folder, "src", "Main.elm")))
        main_src = open(os.path.join(folder, "src", "Main.elm")).read()

        # compile and save: what --quick checks too
        st, d, raw = s.api("compile", {"main": "src/Main.elm", "modules": [{"path": "Main.elm", "source": main_src}]})
        check("compile: the counter", st == 200 and d and d["ok"] and "_Platform_export" in (d["js"] or "") and d["report"] is None, raw[:800])
        bad = main_src.replace("text (String.fromInt model)", "text model")
        st, d, raw = s.api("compile", {"main": "src/Main.elm", "modules": [{"path": "Main.elm", "source": bad}]})
        check("compile: a type error gives the JSON report", st == 200 and d and not d["ok"] and isinstance(d["report"], dict)
              and d["report"].get("type") == "compile-errors", raw[:800])
        st, d, raw = s.api("save", {"path": "Main.elm", "source": main_src + "\n-- edited\n", "base": main_src})
        check("save: with the right base", st == 200 and d["ok"] and open(os.path.join(folder, "src", "Main.elm")).read().endswith("-- edited\n"), raw)
        hist = os.path.join(folder, ".playground-history", "Main.elm")
        check("save: a snapshot", os.path.isdir(hist) and len(os.listdir(hist)) == 1, os.listdir(hist) if os.path.isdir(hist) else "none")
        if a.quick: return
        security(s, folder, work)
        files(s, folder, work)
        st, d, raw = s.api("compile", {"main": "../x.elm", "modules": [{"path": "Main.elm", "source": main_src}]})
        check("compile: main outside src/ is 400", st == 400, raw)
        st, d, raw = s.api("compile", {"main": "src/Main.elm", "modules": [{"path": "Main.elm", "source": main_src}, {"path": "../../evil.elm", "source": "x"}]})
        check("compile: a module outside src/ is 400", st == 400 and not os.path.exists(os.path.join(folder, "evil.elm")), raw)
        st, d, raw = s.api("compile", {"main": "src/Main.elm", "modules": [{"path": "Main.elm", "source": main_src}, {"path": "Util.elm", "source": "module Util exposing (x)\n\nx = 1\n"}]})
        check("compile: two modules", st == 200 and d["ok"], raw[:500])
        st, _, _ = s.raw("POST", "/" + s.token + "/api/list", {"Origin": "http://127.0.0.1:%d" % s.port, "Authorization": "Bearer " + s.token}, "x" * (9 * 1024 * 1024))
        check("a body over 8 MB is 413", st == 413, st)
        # a second server on the same port
        p = subprocess.run(CAP + ["timeout", "60"] + cmd + ["playground", os.path.join(work, "pg2"), "--no-browser", "--port=%d" % s.port],
                           capture_output=True, text=True, env=env, errors="replace")
        check("a port in use: exit 1 and a message", p.returncode == 1 and "in use" in p.stderr, (p.returncode, p.stderr))
    finally:
        s.stop()
    if a.quick: return
    limits(cmd, work, env)
    concurrent(cmd, work, env)
    two_dirs(cmd, work, env)


def security(s, folder, work):
    tok = s.token
    st, h, body = s.get("")
    check("page: 200 text/html", st == 200 and h.get("content-type", "").startswith("text/html") and b"page.js" in body, (st, h))
    check("page: no-referrer, no-store, nosniff, DENY", h.get("referrer-policy") == "no-referrer" and h.get("cache-control") == "no-store"
          and h.get("x-content-type-options") == "nosniff" and h.get("x-frame-options") == "DENY", h)
    st, h, _ = s.raw("GET", "/")
    check("token: / is 403", st == 403, st)
    st, h, _ = s.raw("GET", "/index.html")
    check("token: a file without it is 403", st == 403, st)
    st, h, _ = s.raw("GET", "/" + "0" * 32 + "/")
    check("token: a wrong one is 403", st == 403, st)
    st, h, _ = s.raw("GET", "/" + tok[:-1] + "/")
    check("token: one digit short is 403", st == 403, st)
    st, h, _ = s.raw("GET", "/" + tok + "x/")
    check("token: one more character is 403", st == 403, st)
    st, h, _ = s.raw("GET", "/" + tok)
    check("token: /TOKEN goes to /TOKEN/", st == 302 and h.get("location") == "/" + tok + "/", (st, h))
    st, d, _ = s.raw("POST", "/" + "0" * 32 + "/api/list", {"Origin": "http://127.0.0.1:%d" % s.port, "Authorization": "Bearer " + tok}, "{}")
    check("token: POST with a wrong one in the path is 403", st == 403, st)
    st, h, _ = s.get("", host="evil.example:%d" % s.port)
    check("Host: another name is 421 (DNS rebinding)", st == 421, st)
    st, h, _ = s.get("", host="127.0.0.1:%d" % (s.port + 1))
    check("Host: another port is 421", st == 421, st)
    st, h, _ = s.get("", host="localhost:%d" % s.port)
    check("Host: localhost:PORT is served", st == 200, st)
    c = socket.create_connection(("127.0.0.1", s.port), timeout=30)
    c.sendall(("GET /%s/ HTTP/1.0\r\n\r\n" % tok).encode())
    reply = b""
    while True:
        chunk = c.recv(65536)
        if not chunk: break
        reply += chunk
    c.close()
    check("Host: none (HTTP/1.0) is 421", reply.startswith(b"HTTP/1.1 421") or reply.startswith(b"HTTP/1.0 421"), reply[:100])
    st, d, _ = s.api("list", {}, origin=None)
    check("Origin: none on POST is 403", st == 403, st)
    st, d, _ = s.api("list", {}, origin="http://evil.example")
    check("Origin: another site is 403", st == 403, st)
    st, d, _ = s.api("list", {}, origin="http://127.0.0.1:%d" % (s.port + 1))
    check("Origin: another port is 403", st == 403, st)
    st, d, _ = s.api("list", {}, origin="null")
    check("Origin: null (a sandboxed frame) is 403", st == 403, st)
    st, d, _ = s.api("list", {}, auth=None)
    check("Authorization: none is 403", st == 403, st)
    st, d, _ = s.api("list", {}, auth="Bearer " + "0" * 32)
    check("Authorization: a wrong token is 403", st == 403, st)
    # PG-3b: the comparisons are constant-time; these are the edges of it
    other = lambda t, i: t[:i] + ("0" if t[i] != "0" else "1") + t[i + 1:]
    for i in (0, 31):
        st, h, _ = s.raw("GET", "/" + other(tok, i) + "/")
        check("token: digit %d wrong is 403" % i, st == 403, st)
        st, d, _ = s.api("list", {}, auth="Bearer " + other(tok, i))
        check("Authorization: digit %d wrong is 403" % i, st == 403, st)
    for label, bad in [("one more", "Bearer " + tok + "0"), ("one short", "Bearer " + tok[:-1]), ("bearer", "bearer " + tok),
                       ("two spaces", "Bearer  " + tok), ("no Bearer", tok), ("upper case", "Bearer " + tok.upper())]:
        st, d, _ = s.api("list", {}, auth=bad)
        check("Authorization: %s is 403" % label, st == 403 or (label == "upper case" and tok == tok.upper()), st)
    st, h, _ = s.raw("GET", "/" + other(tok, 31))
    check("token: /TOKEN with digit 31 wrong is 403, not a redirect", st == 403, st)
    st, d, _ = s.api("list", {}, origin="http://localhost:%d" % s.port)
    check("Origin: http://localhost:PORT is taken", st == 200, st)
    st, d, raw = s.api("list", {})
    check("list: 200 with Main.elm", st == 200 and [m["path"] for m in d["modules"]] == ["Main.elm"], raw)
    st, h, _ = s.get("api/list")
    check("api: GET is 405", st == 405, st)
    st, h, _ = s.raw("POST", "/" + tok + "/index.html", {"Origin": "http://127.0.0.1:%d" % s.port, "Authorization": "Bearer " + tok}, "{}")
    check("POST to a file is 405", st == 405, st)
    st, d, _ = s.api("nothing", {})
    check("api: an unknown name is 404", st == 404, st)
    st, h, _ = s.raw("PUT", "/" + tok + "/api/save", {"Origin": "http://127.0.0.1:%d" % s.port, "Authorization": "Bearer " + tok}, "{}")
    check("PUT is 405", st == 405, st)
    st, d, raw = s.api("save", None, raw="not json")
    check("api: a body that is not JSON is 400", st == 400, raw)
    st, h, b = s.get("api/health")
    check("api/health: 200", st == 200, st)
    for f, mime in [("page.js", "text/javascript"), ("js/glue.mjs", "text/javascript"), ("js/disk.mjs", "text/javascript"),
                    ("vendor/codemirror.js", "text/javascript"), ("style.css", "text/css"), ("examples/index.json", "application/json")]:
        st, h, b = s.get(f)
        check("page file " + f, st == 200 and h.get("content-type", "").startswith(mime) and len(b) > 100, (st, h.get("content-type")))
    for f in ["firmiana-icon-32.png", "firmiana-icon-180.png"]:   # PG-7b
        st, h, b = s.get(f)
        check("page file " + f, st == 200 and h.get("content-type") == "image/png" and b.startswith(b"\x89PNG"), (st, h.get("content-type")))
    st, h, b = s.get("manifest.json")
    m = json.loads(b) if st == 200 else {}
    check("manifest.json: local, the folder", m.get("local") is True and m.get("dir") == folder, b)
    st, h, b = s.get("bundle/elm.json")
    check("bundle/elm.json is the folder's elm.json", st == 200 and b == open(os.path.join(folder, "elm.json"), "rb").read(), st)
    for p in ["js/../index.html", "nothing.js", "..%2F..%2Fetc%2Fpasswd", "compile_worker.mjs"]:
        st, h, b = s.get(p)
        check("page file " + p + " is 404", st == 404, st)


def files(s, folder, work):
    src = os.path.join(folder, "src")
    outside = os.path.join(work, "outside")
    os.makedirs(outside)
    escapes = ["../x.elm", "../../x.elm", "/tmp/x.elm", "a/B.elm", "Main.js", "Foo/../Main.elm", "C:\\x.elm", "..\\x.elm", "A\\B.elm",
               "Main.elm\u0000", ".Hidden.elm", "A//B.elm", "A/./B.elm", "", "src/Main.elm", "Ma in.elm", "Ü.elm", "x.elm"]
    for p in escapes:
        st, d, raw = s.api("save", {"path": p, "source": "x"})
        check("save refuses the path %r (400)" % p, st == 400, raw)
    st, d, raw = s.api("delete", {"path": "elm.json", "base": open(os.path.join(folder, "elm.json")).read()})
    check("delete refuses elm.json", st == 400 and os.path.isfile(os.path.join(folder, "elm.json")), raw)
    left = [f for f in os.listdir(work) if f not in ("home", "pg", "outside", "pg2")]
    check("nothing was written outside the folder", left == [] and os.listdir(outside) == [] and not os.path.exists(os.path.join(folder, "x.elm")), left)
    # symbolic links
    os.symlink(outside, os.path.join(src, "Link"))
    st, d, raw = s.api("save", {"path": "Link/X.elm", "source": "module Link.X exposing (..)\n"})
    check("save through a linked folder is refused", st in (403, 409) and os.listdir(outside) == [], (st, raw, os.listdir(outside)))
    open(os.path.join(outside, "Y.elm"), "w").write("secret")
    os.symlink(os.path.join(outside, "Y.elm"), os.path.join(src, "Y.elm"))
    st, d, raw = s.api("save", {"path": "Y.elm", "source": "overwritten", "base": "secret"})
    check("save over a linked file is refused", st in (403, 409) and open(os.path.join(outside, "Y.elm")).read() == "secret", raw)
    st, d, raw = s.api("read", {"path": "Y.elm"})
    check("read of a linked file is 404", st == 404, raw)
    st, d, raw = s.api("read", {"path": "Link/Y.elm"})
    check("read through a linked folder is 404", st == 404, raw)
    st, d, raw = s.api("list", {})
    check("list leaves out the links", st == 200 and [m["path"] for m in d["modules"]] == ["Main.elm"], raw)
    st, d, raw = s.api("delete", {"path": "Y.elm", "base": "secret"})
    check("delete of a linked file is refused", st in (403, 409) and os.path.exists(os.path.join(outside, "Y.elm")), raw)
    os.remove(os.path.join(src, "Link")); os.remove(os.path.join(src, "Y.elm"))
    # save with a base
    st, d, raw = s.api("save", {"path": "Data/Stack.elm", "source": "module Data.Stack exposing (..)\n"})
    check("save: a new module in a new folder", st == 200 and open(os.path.join(src, "Data", "Stack.elm")).read() == "module Data.Stack exposing (..)\n", raw)
    st, d, raw = s.api("save", {"path": "Data/Stack.elm", "source": "other"})
    check("save: new over an existing file is 409", st == 409 and d.get("conflict") is True, raw)
    st, d, raw = s.api("save", {"path": "Data/Stack.elm", "source": "other", "base": "stale"})
    check("save: a stale base is 409", st == 409 and open(os.path.join(src, "Data", "Stack.elm")).read().startswith("module"), raw)
    open(os.path.join(src, "Data", "Stack.elm"), "w").write("changed outside\n")
    st, d, raw = s.api("save", {"path": "Data/Stack.elm", "source": "the page's", "base": "module Data.Stack exposing (..)\n"})
    check("save after an outside change is 409, the change kept", st == 409 and open(os.path.join(src, "Data", "Stack.elm")).read() == "changed outside\n", raw)
    st, d, raw = s.api("list", {})
    m = [x for x in d["modules"] if x["path"] == "Data/Stack.elm"]
    check("list: the outside change has its size", m and m[0]["size"] == len("changed outside\n"), raw)
    st, d, raw = s.api("read", {"path": "Data/Stack.elm"})
    check("read: the text on disk", st == 200 and d["source"] == "changed outside\n", raw)
    text = "changed outside\n"
    for i in range(25):
        new = text + "-- %d é λ \"q\" \\ \t\n" % i
        st, d, raw = s.api("save", {"path": "Data/Stack.elm", "source": new, "base": text})
        if st != 200: break
        text = new
    check("save: 25 saves in a row", st == 200 and open(os.path.join(src, "Data", "Stack.elm"), encoding="utf-8").read() == text, raw)
    hist = os.path.join(folder, ".playground-history", "Data.Stack.elm")
    snaps = sorted(os.listdir(hist))
    check("history: saves within 30 s replace the newest snapshot (2 kept)", len(snaps) == 2, snaps)
    check("history: the newest snapshot is the text saved", open(os.path.join(hist, snaps[-1]), encoding="utf-8").read() == text, snaps)
    tmp = [f for f in os.listdir(os.path.join(src, "Data")) if f != "Stack.elm"]
    check("save: no temporary file left", tmp == [], tmp)
    # PG-3b: the closing save of a page (keepalive) and its sync can both arrive; a text that is on disk already is saved
    st, d, raw = s.api("save", {"path": "Data/Stack.elm", "source": text, "base": "some older text"})
    check("save: the text on disk already is 200 whatever the base", st == 200 and d["ok"], raw)
    st, d, raw = s.api("save", {"path": "Data/Stack.elm", "source": text})
    check("save: the text on disk already, as a new file, is 200", st == 200 and d["ok"], raw)
    st, d, raw = s.api("save", {"path": "elm.json", "source": open(os.path.join(folder, "elm.json")).read() + "\n", "base": open(os.path.join(folder, "elm.json")).read()})
    check("save: elm.json can be written", st == 200, raw)
    # delete
    st, d, raw = s.api("delete", {"path": "Data/Stack.elm", "base": "stale"})
    check("delete: a stale base is 409", st == 409 and os.path.exists(os.path.join(src, "Data", "Stack.elm")), raw)
    st, d, raw = s.api("delete", {"path": "Data/Stack.elm", "base": text})
    check("delete: with the right base", st == 200 and not os.path.exists(os.path.join(src, "Data", "Stack.elm")), raw)
    check("delete: the history stays", len(os.listdir(hist)) >= 1, os.listdir(hist))
    st, d, raw = s.api("project", {})
    check("project: the modules with their text", st == 200 and d["dir"] == folder and [m["path"] for m in d["modules"]] == ["Main.elm"]
          and d["modules"][0]["source"].endswith("-- edited\n"), raw[:300])
    # INTEG-41: an answer's size and time are those of its text. The project file's two are only compared with the file at rest: that they
    # are asked before the text is read needs a write between the two, which a test cannot place without chance.
    config = os.stat(os.path.join(folder, "elm.json"))
    check("project: the project file's size and time", d["config"]["size"] == config.st_size and d["config"]["mtime"] == config.st_mtime_ns, raw[:300])
    race = os.path.join(src, "Race.elm")
    text = "module Race exposing (..)\n"
    st, d, raw = s.api("save", {"path": "Race.elm", "source": text})
    now = os.stat(race)
    check("save: the size and time of the file written", st == 200 and d["size"] == now.st_size and d["mtime"] == now.st_mtime_ns, (raw, now))
    st, d, raw = s.api("save", {"path": "Race.elm", "source": text})
    check("save: and of a text that is there already", st == 200 and d["size"] == now.st_size and d["mtime"] == now.st_mtime_ns, (raw, now))
    # A write that follows the rename at once. The server writes a snapshot there, named one past the newest: after a snapshot of 17 nines
    # that is a name of 18 digits, which the listing leaves out, so a link of that name can stand in the history and lead to the module.
    # The other files make the listing take longer than a file system's time step.
    race_hist = os.path.join(folder, ".playground-history", "Race.elm")
    shutil.rmtree(race_hist)
    os.makedirs(race_hist)
    for i in range(20000): open(os.path.join(race_hist, "other%d" % i), "w").close()
    open(os.path.join(race_hist, "9" * 17 + ".snap"), "w").close()
    os.symlink(race, os.path.join(race_hist, "1" + "0" * 17 + ".snap"))
    st, d, raw = s.api("save", {"path": "Race.elm", "source": text + "-- 2\n", "base": text})
    now = os.stat(race)
    check("save: not the time of a write that follows the rename", st == 200 and d["size"] == now.st_size and d["mtime"] < now.st_mtime_ns,
          (raw, now.st_mtime_ns))
    os.remove(race); shutil.rmtree(race_hist)
    # TOOL-POSTRENAME: a .fmn module is saved, listed, compiled (as an import and as the main module) and deleted
    util = "module Util exposing (word)\n\n\nword =\n    \"from fmn\"\n"
    main = "module Main exposing (main)\n\nimport Html exposing (text)\nimport Util\n\n\nmain =\n    text Util.word\n"
    st, d, raw = s.api("save", {"path": "Util.fmn", "source": util})
    check("fmn: a module is saved", st == 200 and os.path.isfile(os.path.join(src, "Util.fmn")), raw)
    st, d, raw = s.api("project", {})
    check("fmn: the project lists it", st == 200 and "Util.fmn" in [m["path"] for m in d["modules"]], raw[:300])
    st, d, raw = s.api("compile", {"main": "src/Main.elm", "modules": [{"path": "Main.elm", "source": main}, {"path": "Util.fmn", "source": util}]})
    check("fmn: compile with an imported .fmn module", st == 200 and d["ok"] and "from fmn" in d["js"], raw[:500])
    st, d, raw = s.api("compile", {"main": "src/Main.fmn", "modules": [{"path": "Main.fmn", "source": main}, {"path": "Util.fmn", "source": util}]})
    check("fmn: compile with src/Main.fmn as the main module", st == 200 and d["ok"] and "from fmn" in d["js"], raw[:500])
    st, d, raw = s.api("delete", {"path": "Util.fmn", "base": util})
    check("fmn: a module is deleted", st == 200 and not os.path.exists(os.path.join(src, "Util.fmn")), raw)
    st, d, raw = s.api("save", {"path": "Util.fic", "source": util})
    check("save refuses the extension .fic (400)", st == 400 and not os.path.exists(os.path.join(src, "Util.fic")), raw)


def limits(cmd, work, env):
    folder = os.path.join(work, "pg-limit")
    main_src = None
    env2 = dict(env, FIRMIANA_PLAYGROUND_CHILD_WAIT="1", FIRMIANA_PLAYGROUND_TIMEOUT_MS="1500")
    s = Server(cmd, folder, env2)
    try:
        main_src = open(os.path.join(folder, "src", "Main.elm")).read()
        t = time.time()
        st, d, raw = s.api("compile", {"main": "src/Main.elm", "modules": [{"path": "Main.elm", "source": main_src}]})
        took = time.time() - t
        check("time limit: the compile is stopped and says so", st == 200 and not d["ok"] and "was stopped" in d["text"] and 1.4 < took < 15, (took, raw[:300]))
        time.sleep(0.5)
        left = compile_children(os.path.join(folder, ".playground-build"))
        check("time limit: the child was killed", left == [], left)
        st, d, raw = s.api("list", {})
        check("time limit: the server goes on", st == 200, raw)
    finally:
        s.stop()
    folder = os.path.join(work, "pg-memory")
    env3 = dict(env, FIRMIANA_PLAYGROUND_CHILD_WAIT="alloc", FIRMIANA_PLAYGROUND_MEMORY_MB="300", FIRMIANA_PLAYGROUND_TIMEOUT_MS="30000")
    s = Server(cmd, folder, env3)
    try:
        main_src = open(os.path.join(folder, "src", "Main.elm")).read()
        t = time.time()
        st, d, raw = s.api("compile", {"main": "src/Main.elm", "modules": [{"path": "Main.elm", "source": main_src}]})
        took = time.time() - t
        check("memory limit: the child fails before the time limit", st == 200 and not d["ok"] and "was stopped" not in d["text"] and took < 25, (took, raw[:300]))
    finally:
        s.stop()


def concurrent(cmd, work, env):
    """PG-3b: a compile (its child waits, 20 s limit) while the server answers others; a newer compile cancels it"""
    folder = os.path.join(work, "pg-busy")
    build = os.path.join(folder, ".playground-build")
    env2 = dict(env, FIRMIANA_PLAYGROUND_CHILD_WAIT="1", FIRMIANA_PLAYGROUND_TIMEOUT_MS="20000")
    s = Server(cmd, folder, env2)
    results = {}

    def compile_in_thread(key, source):
        def go():
            t = time.time()
            st, d, raw = s.api("compile", {"main": "src/Main.elm", "modules": [{"path": "Main.elm", "source": source}]})
            results[key] = (st, d, raw, time.time() - t, time.time())
        th = threading.Thread(target=go, daemon=True)
        th.start()
        return th

    try:
        main_src = open(os.path.join(folder, "src", "Main.elm")).read()
        t0 = time.time()
        first = compile_in_thread("first", main_src)
        time.sleep(1.0)
        kids = compile_children(build)
        check("busy: the compile's child runs", len(kids) == 1, kids)
        t = time.time()
        st, d, raw = s.api("save", {"path": "Main.elm", "source": main_src + "\n-- while compiling\n", "base": main_src})
        took = time.time() - t
        check("busy: a save is answered while the compile runs", st == 200 and took < 2 and "first" not in results, (st, took, raw))
        st, d, raw = s.api("list", {})
        check("busy: list is answered", st == 200 and "first" not in results, (st, raw))
        st, d, raw = s.api("project", {})
        check("busy: the module list (project) is answered", st == 200 and "first" not in results, (st, raw[:200]))
        st, h, b = s.get("js/disk.mjs")
        check("busy: a page file is answered", st == 200 and len(b) > 100 and "first" not in results, st)
        hist = os.path.join(folder, ".playground-history", "Main.elm")
        check("busy: history is written", os.path.isdir(hist) and len(os.listdir(hist)) >= 1 and "first" not in results, hist)
        second = compile_in_thread("second", main_src + "\n-- second\n")
        first.join(10)
        r = results.get("first")
        check("cancel: a newer compile stops the running one, which says so", r is not None and r[0] == 200 and r[1] and r[1]["ok"] is False
              and r[1].get("cancelled") is True and "newer compile" in r[1]["text"] and r[4] - t0 < 8, r and (r[0], r[2][:300], r[4] - t0))
        time.sleep(0.5)
        kids2 = compile_children(build)
        check("cancel: one child at a time (the first was killed)", len(kids2) == 1 and kids2 != kids, (kids, kids2))
        check("cancel: the newer compile still runs", "second" not in results, results.get("second"))
        third = compile_in_thread("third", main_src + "\n-- third\n")
        second.join(10)
        time.sleep(0.5)
        check("cancel: again (one child)", results.get("second", (0, {}))[1].get("cancelled") is True and len(compile_children(build)) == 1,
              (results.get("second"), compile_children(build)))
        st, d, raw = s.api("save", {"path": "Main.elm", "source": main_src, "base": main_src + "\n-- while compiling\n"})
        check("busy: a second save while the third compile runs", st == 200 and "third" not in results, (st, raw))
    finally:
        s.stop()
    time.sleep(1.5)
    left = compile_children(build)
    check("stop: the compile's child goes with the server", left == [], left)
    for pid in left:
        try: os.kill(int(pid), 9)
        except OSError: pass


TWO_MAIN = """module Main exposing (main)

import Html exposing (text)
import Shared
import Util


main =
    text (Util.greeting ++ Shared.name)
"""


def two_dirs(cmd, work, env):
    """PG-3b: elm.json with source-directories src, lib and ../shared (outside the folder: compiled, not listed, never written)"""
    folder = os.path.join(work, "pg-dirs")
    shared = os.path.join(work, "shared")
    for d in (os.path.join(folder, "src"), os.path.join(folder, "lib"), shared):
        os.makedirs(d)
    starter = None
    # the starter elm.json of an empty folder, with three directories
    s0 = Server(cmd, os.path.join(work, "pg-starter"), env)
    try:
        starter = open(os.path.join(work, "pg-starter", "elm.json")).read()
    finally:
        s0.stop()
    open(os.path.join(folder, "elm.json"), "w").write(starter.replace('"src"', '"src",\n        "lib/",\n        "../shared"'))
    open(os.path.join(folder, "src", "Main.elm"), "w").write(TWO_MAIN)
    util = 'module Util exposing (greeting)\n\n\ngreeting =\n    "hello from lib "\n'
    open(os.path.join(folder, "lib", "Util.elm"), "w").write(util)
    shared_src = 'module Shared exposing (name)\n\n\nname =\n    "and shared"\n'
    open(os.path.join(shared, "Shared.elm"), "w").write(shared_src)
    s = Server(cmd, folder, env)
    try:
        st, d, raw = s.api("list", {})
        check("dirs: list has both directories inside, not the one outside", st == 200 and [m["path"] for m in d["modules"]] == ["Main.elm", "Util.elm"], raw)
        st, d, raw = s.api("project", {})
        check("dirs: project has lib's text", st == 200 and [m["source"] for m in d["modules"] if m["path"] == "Util.elm"] == [util], raw[:300])
        st, d, raw = s.api("read", {"path": "Util.elm"})
        check("dirs: read finds lib/Util.elm", st == 200 and d["source"] == util, raw)
        st, d, raw = s.api("read", {"path": "Shared.elm"})
        check("dirs: read does not reach the directory outside", st == 404, raw)
        util2 = util.replace("hello from lib", "edited in lib")
        st, d, raw = s.api("save", {"path": "Util.elm", "source": util2, "base": util})
        check("dirs: a save goes to lib/Util.elm", st == 200 and open(os.path.join(folder, "lib", "Util.elm")).read() == util2
              and not os.path.exists(os.path.join(folder, "src", "Util.elm")), raw)
        st, d, raw = s.api("save", {"path": "Extra/New.elm", "source": "module Extra.New exposing (..)\n\n\nx =\n    1\n"})
        check("dirs: a new module goes to the first directory", st == 200 and os.path.isfile(os.path.join(folder, "src", "Extra", "New.elm")), raw)
        util3 = util.replace("hello from lib", "unsaved page text")
        st, d, raw = s.api("compile", {"main": "src/Main.elm", "modules": [{"path": "Main.elm", "source": TWO_MAIN}, {"path": "Util.elm", "source": util3}]})
        check("dirs: compile with lib and ../shared", st == 200 and d["ok"] and "unsaved page text" in (d["js"] or "") and "and shared" in (d["js"] or ""), raw[:600])
        b = os.path.join(folder, ".playground-build")
        check("dirs: the build has lib/Util.elm, not src/Util.elm", os.path.isfile(os.path.join(b, "lib", "Util.elm"))
              and not os.path.exists(os.path.join(b, "src", "Util.elm")), sorted(os.listdir(b)))
        st, d, raw = s.api("compile", {"main": "src/Main.elm", "modules": [{"path": "Main.elm", "source": TWO_MAIN.replace("Util.greeting", "Util.nothing")},
                                                                          {"path": "Util.elm", "source": util3}]})
        check("dirs: an error in Main is reported", st == 200 and not d["ok"] and isinstance(d["report"], dict), raw[:400])
        st, d, raw = s.api("compile", {"main": "src/Main.elm", "modules": [{"path": "Main.elm", "source": TWO_MAIN}]})
        check("dirs: a module that the page dropped leaves the build", st == 200 and not d["ok"] and not os.path.exists(os.path.join(b, "lib", "Util.elm")), raw[:400])
        st, d, raw = s.api("save", {"path": "Shared.elm", "source": "module Shared exposing (name)\n\n\nname =\n    \"x\"\n"})
        check("dirs: a module of the outside directory is new in src, the outside file kept", st == 200 and os.path.isfile(os.path.join(folder, "src", "Shared.elm"))
              and open(os.path.join(shared, "Shared.elm")).read() == shared_src, raw)
        os.remove(os.path.join(folder, "src", "Shared.elm"))
        # a source directory that is a link is not listed or written
        os.symlink(shared, os.path.join(folder, "linked"))
        el = open(os.path.join(folder, "elm.json")).read()
        st, d, raw = s.api("save", {"path": "elm.json", "source": el.replace('"lib/"', '"linked"'), "base": el})
        st, d, raw = s.api("list", {})
        check("dirs: a linked directory is not listed", st == 200 and [m["path"] for m in d["modules"]] == ["Extra/New.elm", "Main.elm"], raw)
        st, d, raw = s.api("save", {"path": "Shared.elm", "source": "x", "base": shared_src})
        check("dirs: nor written through", st == 409 and open(os.path.join(shared, "Shared.elm")).read() == shared_src, raw)
        el2 = open(os.path.join(folder, "elm.json")).read()
        st, d, raw = s.api("save", {"path": "elm.json", "source": "{ not json", "base": el2})
        st, d, raw = s.api("list", {})
        check("dirs: an elm.json that cannot be read means src", st == 200 and [m["path"] for m in d["modules"]] == ["Extra/New.elm", "Main.elm"], raw)
        st, d, raw = s.api("save", {"path": "elm.json", "source": el2.replace('"src",', '').replace('"linked",', '').replace('"linked"', ''), "base": "{ not json"})
        st, d, raw = s.api("save", {"path": "Z.elm", "source": "module Z exposing (..)\n"})
        check("dirs: no directory inside the folder: nothing is written", st == 403 and not os.path.exists(os.path.join(folder, "Z.elm")), (st, raw, open(os.path.join(folder, "elm.json")).read()[:200]))
    finally:
        s.stop()


if __name__ == "__main__":
    main()
