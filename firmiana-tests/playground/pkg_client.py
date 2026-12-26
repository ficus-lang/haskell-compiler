#!/usr/bin/env python3
"""PG-5: the server checks of the package picker and the theme of `fmn playground`.

  pkg_client.py --firmiana BIN [--home DIR]     (BIN: a name in bin/ or a path)

Each server runs with --no-browser on a fresh folder under TMPDIR, with FIRMIANA_HOME a fresh copy of elm-home-difftest/0.19.3 (or
--home) and no network: the package list comes from a web server of this script (FIRMIANA_PLAYGROUND_INDEX_URL). Checks: the token,
Origin and Authorization on the four new endpoints; the list is fetched once, kept, refreshed, and kept when a refresh fails;
add and remove (with the pruning of indirect packages); a failure leaves the project file byte for byte; while a compile or a
change runs the others are refused; a firmiana.json folder; the theme across a restart.
PG-6b: a Firmiana project whose firmiana.lock holds packages from git (local bare repositories, as firmiana-tests/t5/gitpkgcmds.py):
add and remove Elm's and git's packages, with an empty package cache too; a refusal or a failure leaves elm.json and firmiana.lock.
Prints ok/FAIL lines and `playground-packages: N checks, M failed`; exit 1 on a failure."""
import argparse, http.server, json, os, shutil, subprocess, sys, tempfile, threading, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pg_client as pg
from pg_client import Server, check, compile_children
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "t5"))
import gitpkgcmds

LIST = [{"name": n, "summary": s, "license": "BSD-3-Clause", "version": v} for n, s, v in [
    ("elm/random", "Generate random numbers and values", "1.0.0"),
    ("elm/regex", "Work with regular expressions", "1.0.0"),
    ("elm/http", "Make HTTP requests", "2.0.0"),
    ("nobody/nothing", "No such package \"quoted\" é", "1.0.0")]]


class Index(http.server.ThreadingHTTPServer):
    """the package list at /search.json; `body` is what it answers, `hits` how often it was asked"""
    def __init__(self):
        self.body, self.hits = json.dumps(LIST).encode(), 0

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(h):
                self.hits += 1
                h.send_response(200)
                h.send_header("Content-Type", "application/json")
                h.send_header("Content-Length", str(len(self.body)))
                h.end_headers()
                h.wfile.write(self.body)

            def log_message(h, *a):
                pass

        super().__init__(("127.0.0.1", 0), Handler)
        self.url = "http://127.0.0.1:%d/search.json" % self.server_address[1]
        threading.Thread(target=self.serve_forever, daemon=True).start()


def read(path):
    with open(path, "rb") as f:
        return f.read()


def deps(text):
    return json.loads(text)["dependencies"]


def endpoints(s):
    for name in ("packages", "package-add", "package-remove", "theme"):
        body = {"name": "elm/random", "theme": "dark"}
        codes = [s.api(name, body, auth=None)[0], s.api(name, body, auth="Bearer " + "0" * 32)[0],
                 s.api(name, body, origin="http://evil.example")[0], s.api(name, body, origin=None)[0],
                 s.raw("POST", "/" + "0" * 32 + "/api/" + name, {"Origin": "http://127.0.0.1:%d" % s.port, "Authorization": "Bearer " + s.token}, "{}")[0],
                 s.get("api/" + name)[0]]
        check("token: %s refuses a missing or wrong token and Origin, and GET" % name, codes == [403, 403, 403, 403, 403, 405], codes)


def listing(s, index, home):
    st, d, raw = s.api("packages", {})
    check("list: fetched", st == 200 and d["ok"] and d["packages"] == LIST and d["error"] is None and d["fetchedAt"] and index.hits == 1, raw[:600])
    check("list: cached under the fmn home", read(os.path.join(home, "playground", "elm-search.json")) == index.body)
    st, d, raw = s.api("packages", {})
    check("list: the second time from the cache", d["ok"] and index.hits == 1 and 0 <= d["now"] - d["fetchedAt"] < 60000, (index.hits, raw[:200]))
    st, d, raw = s.api("packages", {"refresh": True})
    check("list: Refresh fetches again", d["ok"] and index.hits == 2, (index.hits, raw[:200]))
    good = index.body
    index.body = b"<html>not a list</html>"
    st, d, raw = s.api("packages", {"refresh": True})
    check("list: an answer that is no list keeps the cache and says so", d["ok"] and d["packages"] == LIST and "not a package list" in d["error"], raw[:600])
    index.body = good


def changes(s, folder):
    elm = os.path.join(folder, "elm.json")
    before = read(elm)
    st, d, raw = s.api("package-add", {"name": "elm/random"})
    check("add: elm/random", st == 200 and d["ok"] and "elm/random" in deps(read(elm))["direct"] and d["config"]["source"].encode() == read(elm)
          and d["config"]["path"] == "elm.json", raw[:800])
    hist = os.path.join(folder, ".playground-history", "elm.json")
    check("add: the old elm.json is in the history", os.path.isdir(hist) and any(read(os.path.join(hist, f)) == before for f in os.listdir(hist)))
    st, d, raw = s.api("package-add", {"name": "elm/random"})
    check("add: again says it is installed", d["ok"] and "already installed" in d["text"], raw[:600])
    now = read(elm)
    st, d, raw = s.api("package-add", {"name": "nobody/nothing"})
    check("add: an unknown package is an error and elm.json stays", st == 200 and d["ok"] is False and "UNKNOWN PACKAGE" in d["text"] and read(elm) == now, raw[:800])
    for bad in ("--help", "elm", "a/b/c", "../x", "elm/ran dom", "-a/b", ".a/b"):
        st, d, raw = s.api("package-add", {"name": bad})
        check("add: %r is 400" % bad, st == 400 and read(elm) == now, raw[:300])
    st, d, raw = s.api("package-add", {})
    check("add: no name is 400", st == 400, raw[:300])

    st, d, raw = s.api("package-add", {"name": "elm/http"})
    check("add: elm/http brings elm/bytes and elm/file", d["ok"] and {"elm/bytes", "elm/file"} <= set(deps(read(elm))["indirect"]), raw[:800])
    st, d, raw = s.api("package-remove", {"name": "elm/http"})
    after = deps(read(elm))
    check("remove: elm/http goes, and what only it needed", d["ok"] and "elm/http" not in after["direct"]
          and not {"elm/bytes", "elm/file", "elm/http"} & set(after["indirect"]) and "elm/json" in after["indirect"], (after, raw[:600]))
    st, d, raw = s.api("package-remove", {"name": "elm/html"})
    after = deps(read(elm))
    check("remove: a package that another needs becomes indirect", d["ok"] and "elm/html" not in after["direct"] and after["indirect"].get("elm/html") == "1.0.0", (after, raw[:600]))
    st, d, raw = s.api("package-remove", {"name": "elm/browser"})
    after = deps(read(elm))
    check("remove: the last user goes, its indirect packages too (elm/json stays: every application has it)",
          d["ok"] and after == {"direct": {"elm/core": "1.0.5", "elm/random": "1.0.0"}, "indirect": {"elm/json": "1.1.3", "elm/time": "1.0.0"}}, (after, raw[:600]))
    now = read(elm)
    st, d, raw = s.api("package-remove", {"name": "elm/core"})
    check("remove: elm/core is refused", d["ok"] is False and "every project needs it" in d["text"] and read(elm) == now, raw[:600])
    st, d, raw = s.api("package-remove", {"name": "elm/url"})
    check("remove: a package that is not a direct dependency is refused", d["ok"] is False and "not a direct dependency" in d["text"] and read(elm) == now, raw[:600])
    st, d, raw = s.api("save", {"path": "Main.elm", "source": "module Main exposing (main)\n\nimport Html exposing (text)\nimport Random\n\n\nmain =\n    text \"x\"\n",
                                "base": read(os.path.join(folder, "src", "Main.elm")).decode()})
    s.api("package-add", {"name": "elm/html"})
    st, d, raw = s.api("compile", {"main": "src/Main.elm", "modules": [{"path": "Main.elm", "source": read(os.path.join(folder, "src", "Main.elm")).decode()}]})
    check("compile: a program that imports the added package", st == 200 and d["ok"], raw[:800])


# written by hand: not as `fmn install` would write it
ODD = b"""{"type":"application","source-directories":["src"],"elm-version":"0.19.3",
  "dependencies":{"direct":{"elm/html":"1.0.0","elm/core":"1.0.5","elm/browser":"1.0.2"},
  "indirect":{"elm/json":"1.1.3","elm/time":"1.0.0","elm/url":"1.0.0","elm/virtual-dom":"1.0.3"}},
  "test-dependencies":{"direct":{},"indirect":{}}}
"""


def failing(cmd, work, env, home):
    """a package that does not build: install writes elm.json, fails, and the server puts the old bytes back"""
    broken = os.path.join(work, "home-broken")
    shutil.copytree(home, broken, symlinks=True)
    src = os.path.join(broken, "0.19.3", "packages", "elm", "random", "1.0.0")
    with open(os.path.join(src, "src", "Random.elm"), "a") as f:
        f.write("\nbroken = (\n")
    for name in ("artifacts.dat", "artifacts-firmiana.dat"):
        if os.path.exists(os.path.join(src, name)):
            os.remove(os.path.join(src, name))
    folder = os.path.join(work, "pg-odd")
    os.makedirs(os.path.join(folder, "src"))
    with open(os.path.join(folder, "elm.json"), "wb") as f:
        f.write(ODD)
    s = Server(cmd, folder, dict(env, FIRMIANA_HOME=broken))
    try:
        st, d, raw = s.api("package-add", {"name": "elm/random"})
        check("failure: a package that does not build is an error", st == 200 and d["ok"] is False and d["text"], raw[:800])
        check("failure: elm.json is byte for byte as before", read(os.path.join(folder, "elm.json")) == ODD, read(os.path.join(folder, "elm.json")))
    finally:
        s.stop()


def busy(cmd, work, env):
    """a child waits (FIRMIANA_PLAYGROUND_CHILD_WAIT) until the 8 s limit: a compile and a package change refuse each other"""
    folder = os.path.join(work, "pg-busy2")
    build = os.path.join(folder, ".playground-build")
    s = Server(cmd, folder, dict(env, FIRMIANA_PLAYGROUND_CHILD_WAIT="1", FIRMIANA_PLAYGROUND_TIMEOUT_MS="8000"))
    results = {}

    def in_thread(key, name, obj):
        def go():
            results[key] = s.api(name, obj)
        th = threading.Thread(target=go, daemon=True)
        th.start()
        return th

    try:
        elm = os.path.join(folder, "elm.json")
        before = read(elm)
        main_src = read(os.path.join(folder, "src", "Main.elm")).decode()
        compiling = {"main": "src/Main.elm", "modules": [{"path": "Main.elm", "source": main_src}]}
        first = in_thread("compile", "compile", compiling)
        time.sleep(1.0)
        for verb in ("package-add", "package-remove"):
            st, d, raw = s.api(verb, {"name": "elm/browser"})
            check("busy: %s is refused while a compile runs" % verb, st == 409 and d["busy"] and "compile" in d["error"] and "compile" not in results, (st, raw))
        check("busy: the compile's child goes on, and elm.json is as it was", len(compile_children(build)) == 1 and read(elm) == before, compile_children(build))
        first.join(20)
        adding = in_thread("add", "package-add", {"name": "elm/random"})
        time.sleep(1.0)
        check("busy: the change's child runs", "add" not in results, results.get("add"))
        st, d, raw = s.api("compile", compiling)
        check("busy: a compile while a change runs is refused", st == 200 and d["ok"] is False and d["cancelled"] and "added or removed" in d["text"] and "add" not in results, raw)
        st, d, raw = s.api("package-remove", {"name": "elm/browser"})
        check("busy: a second change is refused", st == 409 and d["busy"], (st, raw))
        st, d, raw = s.api("save", {"path": "elm.json", "source": before.decode() + "\n", "base": before.decode()})
        check("busy: a save of elm.json is refused while a change runs", st == 409 and d["busy"] and read(elm) == before, (st, raw))
        st, d, raw = s.api("save", {"path": "Main.elm", "source": main_src + "\n", "base": main_src})
        check("busy: a module is saved while a change runs", st == 200 and "add" not in results, (st, raw))
        adding.join(20)
        r = results.get("add")
        check("busy: the change that took too long is an error and elm.json stays", r and r[0] == 200 and r[1]["ok"] is False and "took longer" in r[1]["text"]
              and read(elm) == before, r and r[2][:400])
    finally:
        s.stop()


def firmiana_json(cmd, work, env):
    folder = os.path.join(work, "pg-fmn")
    os.makedirs(os.path.join(folder, "src"))
    fmn = os.path.join(folder, "firmiana.json")
    with open(fmn, "wb") as f:
        f.write(ODD)
    s = Server(cmd, folder, env)
    try:
        st, d, raw = s.api("project", {})
        check("firmiana.json: the project file of the folder", st == 200 and d["config"]["path"] == "firmiana.json" and d["config"]["source"].encode() == ODD, raw[:600])
        st, d, raw = s.api("package-add", {"name": "elm/random"})
        check("firmiana.json: add writes it", d["ok"] and "elm/random" in deps(read(fmn))["direct"] and not os.path.exists(os.path.join(folder, "elm.json")), raw[:800])
        st, d, raw = s.api("save", {"path": "elm.json", "source": "{}"})
        check("firmiana.json: no elm.json is made beside it", st == 403 and not os.path.exists(os.path.join(folder, "elm.json")), raw)
        st, d, raw = s.api("list", {})
        check("firmiana.json: list gives its time", d["config"]["path"] == "firmiana.json" and d["config"]["mtime"], raw[:400])
    finally:
        s.stop()


def theme(cmd, work, env, home):
    folder = os.path.join(work, "pg-theme")
    settings = os.path.join(home, "playground", "settings.json")

    def shown(s):
        st, h, body = s.get("")
        return body.split(b"<html", 1)[1].split(b">", 1)[0]

    s = Server(cmd, folder, env)
    try:
        check("theme: system at first", b'data-server-theme="system"' in shown(s), shown(s))
        st, d, raw = s.api("theme", {"theme": "dark"})
        check("theme: stored under the fmn home", st == 200 and json.loads(read(settings)) == {"theme": "dark"}, raw)
        check("theme: the page carries it", b'data-server-theme="dark"' in shown(s), shown(s))
    finally:
        s.stop()
    s = Server(cmd, folder, env)
    try:
        check("theme: kept over a restart", b'data-server-theme="dark"' in shown(s), shown(s))
        st, d, raw = s.api("theme", {"theme": "\"><script>"})
        check("theme: anything else is system", st == 200 and b'data-server-theme="system"' in shown(s) and json.loads(read(settings)) == {"theme": "system"}, shown(s))
        st, d, raw = s.api("theme", {})
        check("theme: no theme is 400", st == 400, raw)
    finally:
        s.stop()


def git_packages(cmd, work, env, pristine):
    """PG-6b: Add and Remove where firmiana.lock holds packages from git"""
    remote = gitpkgcmds.Remote(os.path.join(work, "remote"))
    remote.publish("alice/matrix", gitpkgcmds.matrix(), "1.0.0")
    tensor = remote.publish("bob/tensor", gitpkgcmds.package("bob/tensor", {"Tensor": "module Tensor exposing (rank)\n\n\nrank : Int\nrank =\n    2\n"}), "1.0.0")
    remote.publish("bob/broken", gitpkgcmds.package("bob/broken", {"Broken": "module Broken exposing (x)\n\n\nx = (\n"}), "1.0.0")

    def fresh_home(name):
        home = os.path.join(work, name)
        shutil.copytree(pristine, home, symlinks=True)
        return dict(env, FIRMIANA_HOME=home, GIT_CONFIG_GLOBAL=gitpkgcmds.git_config(work, remote.root))

    home_env = fresh_home("home-git")
    folder = os.path.join(work, "pg-git")
    os.makedirs(os.path.join(folder, "src"))
    elm, lock, main = os.path.join(folder, "elm.json"), os.path.join(folder, "firmiana.lock"), os.path.join(folder, "src", "Main.elm")
    with open(elm, "w") as f:
        f.write(json.dumps(dict(gitpkgcmds.APP, firmiana={}), indent=4))
    with open(main, "w") as f:
        f.write(gitpkgcmds.MAIN)
    p = subprocess.run(pg.CAP + ["timeout", "600"] + cmd + ["install", "alice/matrix", "1.0.0"], cwd=folder, env=home_env, input=b"y\n", capture_output=True)
    check("git: the project, by `install`", p.returncode == 0 and os.path.exists(lock), (p.returncode, p.stdout[-600:], p.stderr[-600:]))
    if not os.path.exists(lock):
        return

    def locked():
        return json.loads(read(lock))["packages"]

    def direct():
        return deps(read(elm))["direct"]

    def compile(s):
        st, d, raw = s.api("compile", {"main": "src/Main.elm", "modules": [{"path": "Main.elm", "source": read(main).decode()}]})
        return d and d.get("ok"), raw[:600]

    matrix_entry = locked()["alice/matrix"]
    s = Server(cmd, folder, home_env)
    try:
        st, d, raw = s.api("package-add", {"name": "elm/random"})
        check("git: add an Elm package beside a git one", st == 200 and d["ok"] and set(direct()) >= {"alice/matrix", "elm/random"}
              and locked() == {"alice/matrix": matrix_entry}, (raw[:800], read(lock)))
        ok, raw = compile(s)
        check("git: the project compiles after it", ok, raw)
        st, d, raw = s.api("package-add", {"name": "bob/tensor"})
        check("git: add a package from git", d["ok"] and direct().get("bob/tensor") == "1.0.0" and locked().get("bob/tensor", {}).get("commit") == tensor
              and locked()["alice/matrix"] == matrix_entry, (raw[:800], read(lock)))
        st, d, raw = s.api("package-add", {"name": "bob/tensor"})
        check("git: add it again says it is installed", d["ok"] and "already installed" in d["text"], raw[:600])
        st, d, raw = s.api("package-remove", {"name": "bob/tensor"})
        check("git: remove a git package", d["ok"] and "bob/tensor" not in direct() and "alice/matrix" in direct()
              and "bob/tensor" not in deps(read(elm))["indirect"], (raw[:800], read(elm)))
        st, d, raw = s.api("package-remove", {"name": "elm/random"})
        check("git: remove an Elm package beside a git one", d["ok"] and "elm/random" not in direct() and "alice/matrix" in direct()
              and locked()["alice/matrix"] == matrix_entry, (raw[:800], read(elm)))
        ok, raw = compile(s)
        check("git: the project compiles after the removes", ok, raw)
        before = (read(elm), read(lock))
        st, d, raw = s.api("package-add", {"name": "bob/broken"})
        check("git: a git package that does not build is an error", st == 200 and d["ok"] is False and d["text"], raw[:800])
        check("git: and elm.json and firmiana.lock are byte for byte as before", (read(elm), read(lock)) == before, (read(elm), read(lock)))
        st, d, raw = s.api("package-add", {"name": "nobody/nothing"})
        check("git: a package without a repository is an error and nothing changes", d["ok"] is False and d["text"] and (read(elm), read(lock)) == before, raw[:800])
        st, d, raw = s.api("package-remove", {"name": "alice/matrix"})
        check("git: remove the last git package", d["ok"] and "alice/matrix" not in direct(), (raw[:800], read(elm)))
        st, d, raw = s.api("package-add", {"name": "alice/matrix"})
        check("git: add it back: from the lock's commit", d["ok"] and direct().get("alice/matrix") == "1.0.0" and locked()["alice/matrix"] == matrix_entry, (raw[:800], read(lock)))
    finally:
        s.stop()

    # an empty package cache (a fresh clone): the lock's packages are fetched first, as `make` does
    s = Server(cmd, folder, fresh_home("home-git2"))
    try:
        st, d, raw = s.api("package-add", {"name": "elm/random"})
        check("git, empty cache: add", d["ok"] and "elm/random" in direct(), raw[:800])
    finally:
        s.stop()
    s = Server(cmd, folder, fresh_home("home-git3"))
    try:
        st, d, raw = s.api("package-remove", {"name": "elm/random"})
        check("git, empty cache: remove", d["ok"] and "elm/random" not in direct() and "alice/matrix" in direct(), raw[:800])
    finally:
        s.stop()

    # refused: the tag of a locked package has moved, and the cache has to be filled again
    remote.publish("alice/matrix", gitpkgcmds.matrix(4), "1.0.0")
    before = (read(elm), read(lock))
    s = Server(cmd, folder, fresh_home("home-git4"))
    try:
        for verb, name in (("package-add", "elm/random"), ("package-remove", "alice/matrix")):
            st, d, raw = s.api(verb, {"name": name})
            check("git, moved tag: %s is refused and says why" % verb, st == 200 and d["ok"] is False and "MOVED TAG" in d["text"], raw[:800])
            check("git, moved tag: %s changes nothing" % verb, (read(elm), read(lock)) == before, (read(elm), read(lock)))
    finally:
        s.stop()


def run(cmd, work, env, home):
    index = Index()
    env = dict(env, FIRMIANA_PLAYGROUND_INDEX_URL=index.url)
    folder = os.path.join(work, "pg")
    s = Server(cmd, folder, env)
    try:
        check("start: prints the URL", s.url is not None, "".join(s.lines))
        if s.url is None:
            return
        endpoints(s)
        listing(s, index, home)
        changes(s, folder)
    finally:
        s.stop()
    # with the web server gone: the cache answers, and a refresh says why it failed
    index.shutdown()
    index.server_close()
    s = Server(cmd, os.path.join(work, "pg-off"), env)
    try:
        st, d, raw = s.api("packages", {})
        check("offline: the list from the cache", d["ok"] and d["packages"] == LIST and d["error"] is None, raw[:400])
        st, d, raw = s.api("packages", {"refresh": True})
        check("offline: Refresh fails, the list stays", d["ok"] and d["packages"] == LIST and "could not fetch" in d["error"], raw[:600])
        os.remove(os.path.join(home, "playground", "elm-search.json"))
        st, d, raw = s.api("packages", {})
        check("offline: with no cache, an error and no list", st == 200 and d["ok"] is False and d["packages"] == [] and "could not fetch" in d["error"], raw[:600])
    finally:
        s.stop()
    failing(cmd, work, env, home)
    busy(cmd, work, env)
    firmiana_json(cmd, work, env)
    theme(cmd, work, env, home)
    git_packages(cmd, work, env, os.path.join(work, "home-pristine"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--firmiana", required=True)
    ap.add_argument("--home", default=None)
    a = ap.parse_args()
    exe = a.firmiana if os.sep in a.firmiana else os.path.join(pg.W, "bin", a.firmiana)
    cmd = [os.path.abspath(exe)]
    work = tempfile.mkdtemp(prefix="pg5client.", dir=os.environ.get("TMPDIR"))
    home = os.path.join(work, "home")
    shutil.copytree(a.home or os.path.join(pg.W, "elm-home-difftest", "0.19.3"), home, symlinks=True)
    shutil.copytree(home, os.path.join(work, "home-pristine"), symlinks=True)
    env = dict(os.environ, FIRMIANA_HOME=home, https_proxy="http://127.0.0.1:9", http_proxy="http://127.0.0.1:9", no_proxy="127.0.0.1,localhost")
    env.pop("ELM_HOME", None)
    try:
        run(cmd, work, env, home)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print("playground-packages: %d checks, %d failed" % (pg.checks, pg.failed))
    sys.exit(1 if pg.failed else 0)


if __name__ == "__main__":
    main()
