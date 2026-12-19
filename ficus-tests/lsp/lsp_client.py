#!/usr/bin/env python3
"""L1 (docs/notes/L1.md): a scripted client of `ficus lsp`.

  lsp_client.py --elm BIN [--elm-home DIR] [--keep]      (BIN: a name in bin/ or a path)

Works on copies of projects/A (plain Elm) and projects/B (.elm and .fic, the ELMEXT-1 projects) in a new directory under TMPDIR, with a
fresh copy of elm-home-difftest/0.19.3 as FICUS_HOME.  Diagnostics are compared with `make --report=json` of the same build, the regions
mapped here to UTF-16 positions.  Prints ok/FAIL lines and `lsp: N checks, M failed`; exit 1 on a failure.
"""
import argparse, json, os, queue, shutil, signal, subprocess, sys, tempfile, threading, time, urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
W = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))     # the workspace

checks = failed = 0


def check(name, ok, detail=""):
    global checks, failed
    checks += 1
    if ok:
        print("ok   " + name)
    else:
        failed += 1
        print("FAIL " + name + (("\n     " + str(detail)[:2000]) if detail != "" else ""))


def uri(path):
    return "file://" + urllib.parse.quote(path)


class Server:
    def __init__(self, exe, env, cwd):
        self.p = subprocess.Popen([exe, "lsp", "--stdio"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, env=env, cwd=cwd)
        self.inbox = queue.Queue()
        self.ident = 0
        threading.Thread(target=self.reader, daemon=True).start()

    def reader(self):
        out = self.p.stdout
        while True:
            length = None
            while True:
                line = out.readline()
                if not line:
                    self.inbox.put(None)
                    return
                if line == b"\r\n":
                    break
                name, _, value = line.partition(b":")
                if name.lower() == b"content-length":
                    length = int(value)
            self.inbox.put(json.loads(out.read(length).decode("utf-8")))

    def raw(self, data):
        self.p.stdin.write(data)
        self.p.stdin.flush()

    @staticmethod
    def frame(message):
        body = json.dumps(message, ensure_ascii=False).encode("utf-8")
        return b"Content-Length: %d\r\n\r\n" % len(body) + body

    def notify(self, method, params):
        self.raw(self.frame({"jsonrpc": "2.0", "method": method, "params": params}))

    def request(self, method, params):
        self.ident += 1
        self.raw(self.frame({"jsonrpc": "2.0", "id": self.ident, "method": method, "params": params}))
        return self.receive()

    def receive(self, timeout=120):
        try:
            return self.inbox.get(timeout=timeout)
        except queue.Empty:
            return None

    def diagnostics(self):
        """the notifications of one check, {uri: list}; a request after it marks the end"""
        self.ident += 1
        marker = self.ident
        self.raw(self.frame({"jsonrpc": "2.0", "id": marker, "method": "test/marker", "params": {}}))
        found = {}
        while True:
            m = self.receive()
            if m is None:
                return {"?": "no answer"}
            if m.get("id") == marker:
                return found
            if m.get("method") == "textDocument/publishDiagnostics":
                found[m["params"]["uri"]] = m["params"]["diagnostics"]

    def initialize(self):
        # the numbers and the escaped slash are what a real client may send
        return self.request("initialize", {"processId": None, "rootUri": None, "capabilities": {"x": [-1, 1.5, 2e3, True]}})

    def open(self, path):
        self.notify("textDocument/didOpen",
                    {"textDocument": {"uri": uri(path), "languageId": "elm", "version": 1, "text": read(path)}})

    def save(self, path):
        self.notify("textDocument/didSave", {"textDocument": {"uri": uri(path)}, "text": read(path)})

    def symbols(self, path):
        return self.request("textDocument/documentSymbol", {"textDocument": {"uri": uri(path)}})

    def stop(self):
        answer = self.request("shutdown", None)
        self.notify("exit", None)
        return answer, self.p.wait(timeout=30)


def read(path):
    with open(path, encoding="utf-8", newline="") as f:
        return f.read()


def write(path, text):
    time.sleep(0.02)
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write(text)


def flat(message):
    return "".join(x if isinstance(x, str) else x["string"] for x in message)


def utf16(text, row, col):
    lines = text.split("\n")
    line = lines[row - 1].replace("\r", "") if row - 1 < len(lines) else ""
    before = line[:col - 1]
    units = len(before.encode("utf-16-le")) // 2 + max(0, col - 1 - len(before))
    return {"line": row - 1, "character": units}


def make_report(exe, env, root, files):
    """the diagnostics that `make --report=json` gives, as the server should publish them"""
    p = subprocess.run([exe, "make", *files, "--output=/dev/null", "--report=json"], cwd=root, env=env,
                       capture_output=True, timeout=300)
    if p.returncode == 0:
        return {}
    report = json.loads(p.stderr.decode("utf-8")[p.stderr.decode("utf-8").index('{"type":'):])
    if report["type"] == "error":
        path = os.path.join(root, report["path"]) if report["path"] else files[0]
        errors = [{"path": path, "problems": [{"title": report["title"], "message": report["message"],
                   "region": {"start": {"line": 1, "column": 1}, "end": {"line": 1, "column": 1}}}]}]
    else:
        errors = report["errors"]
    found = {}
    for e in errors:
        path = os.path.realpath(os.path.join(root, e["path"]))
        text = read(path)
        for pr in e["problems"]:
            r = pr["region"]
            found.setdefault(uri(path), []).append({
                "range": {"start": utf16(text, r["start"]["line"], r["start"]["column"]),
                          "end": utf16(text, r["end"]["line"], r["end"]["column"])},
                "severity": 1, "code": pr["title"], "source": "ficus", "message": flat(pr["message"])})
    return found


def nonempty(found):
    return {k: v for k, v in found.items() if v}


def names(symbols):
    return [(s["name"], s["kind"], names(s["children"])) for s in symbols]


def ranges_ok(symbols):
    def inside(a, b):
        key = lambda p: (p["line"], p["character"])
        return key(b["start"]) <= key(a["start"]) and key(a["end"]) <= key(b["end"])
    return all(inside(s["selectionRange"], s["range"]) and ranges_ok(s["children"]) for s in symbols)


def framing(exe, env, work):
    s = Server(exe, env, work)
    r = s.initialize()
    caps = (r or {}).get("result", {}).get("capabilities", {})
    check("framing: initialize answers with the capabilities",
          caps.get("documentSymbolProvider") is True and caps.get("textDocumentSync", {}).get("openClose") is True, r)
    s.notify("initialized", {})
    whole = s.frame({"jsonrpc": "2.0", "id": "split-1", "method": "no/such", "params": {}})
    for i in range(0, len(whole), 7):
        s.raw(whole[i:i + 7])
        time.sleep(0.005)
    r = s.receive()
    check("framing: a message in pieces, a string id, unknown method -32601",
          r and r.get("id") == "split-1" and r["error"]["code"] == -32601, r)
    one = s.frame({"jsonrpc": "2.0", "id": 71, "method": "no/such"})
    two = s.frame({"jsonrpc": "2.0", "id": 72, "method": "no/such"})
    s.raw(one + two)
    a, b = s.receive(), s.receive()
    check("framing: two messages in one write", a and b and (a.get("id"), b.get("id")) == (71, 72), (a, b))
    s.raw(b"Content-Length: abc\r\n\r\n{\"junk\":1}")
    s.raw(s.frame({"jsonrpc": "2.0", "id": 73, "method": "no/such"}))
    a, b = s.receive(), s.receive()
    check("framing: bad Content-Length is an error and the next message is read",
          a and a.get("id") is None and a["error"]["code"] == -32700 and b and b.get("id") == 73, (a, b))
    s.raw(b"Content-Type: x\r\n\r\n")
    a = s.receive()
    check("framing: a header without Content-Length", a and a["error"]["code"] == -32700, a)
    s.raw(b"Content-Length: 5\r\n\r\nhello")
    a = s.receive()
    check("framing: a body that is not JSON", a and a["error"]["code"] == -32700, a)
    answer, code = s.stop()
    check("framing: shutdown answers null, exit ends with 0", answer and answer.get("result", 0) is None and code == 0, (answer, code))
    s = Server(exe, env, work)
    s.initialize()
    s.notify("exit", None)
    code = s.p.wait(timeout=30)
    check("framing: exit without shutdown ends with 1", code == 1, code)
    s = Server(exe, env, work)
    s.p.stdin.close()
    check("framing: end of input ends the server", s.p.wait(timeout=30) == 1)


def project(exe, env, root, label):
    """open, break, fix; the same checks for elm.json and ficus.json"""
    src = os.path.join(root, "src")
    main, counter = os.path.join(src, "Main.elm"), os.path.join(src, "Counter.elm")
    s = Server(exe, env, "/")
    s.initialize()

    s.open(main)
    got = s.diagnostics()
    check(label + ": opening a good file publishes an empty list", got == {uri(main): []}, got)

    good = read(main)
    write(main, good + "\n\nbroken : Int\nbroken =\n    Counter.step \"one\" 0\n")
    s.save(main)
    got = s.diagnostics()
    want = make_report(exe, env, root, [main])
    check(label + ": a type error, as make --report=json has it", want and nonempty(got) == want, (got, want))

    write(main, good)
    s.save(main)
    got = s.diagnostics()
    check(label + ": the fix clears it", got == {uri(main): []}, got)

    # a column after characters outside the Basic Multilingual Plane (two UTF-16 units each)
    write(main, good + "\n\nwide : Int\nwide =\n    String.length \"\U0001F600\U0001F600\" + missing\n")
    s.save(main)
    got = s.diagnostics()
    want = make_report(exe, env, root, [main])
    chars = [d["range"]["start"]["character"] for d in got.get(uri(main), [])]
    check(label + ": positions are UTF-16 units", want and nonempty(got) == want and chars == [4 + 14 + 4 + 2 + 3], (got, chars))
    write(main, good)

    good_counter = read(counter)
    write(counter, good_counter.replace("count + delta", "count + delta )"))
    s.save(main)
    got = s.diagnostics()
    want = make_report(exe, env, root, [main])
    check(label + ": a parse error in an imported file goes to that file", uri(counter) in want and nonempty(got) == want, (got, want))

    write(counter, good_counter)
    s.save(main)
    got = s.diagnostics()
    check(label + ": fixing it clears that file", got.get(uri(counter)) == [] and not nonempty(got), got)

    s.stop()


def mixed(exe, env, root):
    src = os.path.join(root, "src")
    main, shapes = os.path.join(src, "Main.elm"), os.path.join(src, "Shapes.fic")
    s = Server(exe, env, "/")
    s.initialize()
    s.open(main)
    s.diagnostics()
    good = read(shapes)
    write(shapes, good.replace("\"Area: \" ++ String.fromInt total", "\"Area: \" ++ total"))
    s.save(main)
    got = s.diagnostics()
    want = make_report(exe, env, root, [main])
    check("mixed: an error in an imported .fic goes to the .fic", list(want) == [uri(shapes)] and nonempty(got) == want, (got, want))

    s.open(shapes)
    got = s.diagnostics()
    want = make_report(exe, env, root, [shapes, main])
    check("mixed: opening the .fic reports the same", nonempty(got) == want, (got, want))

    write(shapes, good)
    s.save(shapes)
    got = s.diagnostics()
    check("mixed: the fix clears both open files", got == {uri(shapes): [], uri(main): []}, got)

    r = s.symbols(shapes)
    found = r.get("result", []) if r else []
    check("symbols: a .fic module with a where block, Vector and Word8",
          names(found) == [("Shape", 10, [("Square", 22, []), ("area", 6, [])]), ("sides", 13, []), ("summary", 12, [])], r)
    check("symbols: ranges hold their names", bool(found) and ranges_ok(found), r)
    r = s.symbols(main)
    found = r.get("result", []) if r else []
    check("symbols: an .elm module",
          names(found) == [("Msg", 10, [("Increment", 22, []), ("Decrement", 22, [])]),
                           ("main", 13, []), ("update", 12, []), ("view", 12, [])], r)
    check("symbols: the name's position", bool(found) and found[0]["selectionRange"]["start"] == {"line": 9, "character": 5}, found[:1])

    other = os.path.join(src, "Other.fic")
    write(other, "module Other exposing (..)\n\n\ntype alias P =\n    { x : Int }\n\n\nsize : Int\nsize =\n    1\n")
    r = s.symbols(other)
    check("symbols: a file that is not open is read; a record alias", r and names(r.get("result", [])) == [("P", 23, []), ("size", 13, [])], r)
    write(other, "module Other exposing (..)\n\nf = (\n")
    r = s.symbols(other)
    check("symbols: a module that does not parse has none", r and r.get("result") == [], r)
    os.remove(other)

    s.notify("textDocument/didClose", {"textDocument": {"uri": uri(shapes)}})
    s.save(main)
    got = s.diagnostics()
    check("mixed: a closed file is no longer published", got == {uri(main): []}, got)
    s.stop()


def project_errors(exe, env, root):
    main = os.path.join(root, "src", "Main.elm")
    manifest = os.path.join(root, "elm.json")
    s = Server(exe, env, "/")
    s.initialize()
    good = read(manifest)
    write(manifest, good.replace("\"elm-version\": \"0.19.3\"", "\"elm-version\": \"0.18.0\""))
    s.open(main)
    got = s.diagnostics()
    want = make_report(exe, env, root, [main])
    check("project: a bad elm.json is one diagnostic on its file", len(nonempty(got)) == 1 and nonempty(got) == want, (got, want))
    write(manifest, good)
    s.save(main)
    got = s.diagnostics()
    check("project: cleared after the fix", got and not nonempty(got), got)

    lone = os.path.join(os.path.dirname(root), "Lone.elm")
    write(lone, "module Lone exposing (x)\n\n\nx =\n    1\n")
    s.open(lone)
    got = s.diagnostics()
    r = s.symbols(lone)
    check("project: a file outside any project: no check, symbols work", got == {} and names(r["result"]) == [("x", 13, [])], (got, r))
    s.stop()


def children(pid):
    found = []
    for task in os.listdir("/proc/%d/task" % pid):
        with open("/proc/%d/task/%s/children" % (pid, task)) as f:
            found += [int(x) for x in f.read().split()]
    return found


def killed(exe, env, root):
    main = os.path.join(root, "src", "Main.elm")
    s = Server(exe, dict(env, FICUS_LSP_CHILD_WAIT="1"), "/")
    s.initialize()
    s.open(main)
    pids = []
    for _ in range(600):
        pids = children(s.p.pid)
        if pids:
            break
        time.sleep(0.05)
    check("child: the check runs in a child process", len(pids) == 1, pids)
    for pid in pids:
        os.kill(pid, signal.SIGKILL)
    got = s.diagnostics()
    d = got.get(uri(main), [])
    check("child: a killed child is one diagnostic",
          len(d) == 1 and d[0]["code"] == "COMPILER CRASH" and "signal 9" in d[0]["message"], got)
    r = s.symbols(main)
    check("child: the server goes on", r and len(r.get("result", [])) > 0, r)
    answer, code = s.stop()
    check("child: and stops cleanly", code == 0, code)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", help="a package home to use (default: a fresh copy of elm-home-difftest/0.19.3)")
    ap.add_argument("--keep", action="store_true")
    a = ap.parse_args()
    exe = os.path.abspath(a.elm) if os.path.exists(a.elm) else os.path.join(W, "bin", a.elm)

    work = os.path.realpath(tempfile.mkdtemp(prefix="lsp."))
    try:
        home = a.elm_home
        if not home:
            home = os.path.join(work, "home")
            shutil.copytree(os.path.join(W, "elm-home-difftest", "0.19.3"), os.path.join(home, "0.19.3"))
        env = dict(os.environ, FICUS_HOME=os.path.abspath(home))
        for name in ("ELM_HOME", "FICUS_LSP_CHILD_WAIT"):
            env.pop(name, None)

        def copy(source, name):
            target = os.path.join(work, name)
            shutil.copytree(os.path.join(HERE, "projects", source), target)
            return target

        framing(exe, env, work)
        project(exe, env, copy("A", "A"), "Elm")
        b = copy("B", "B")
        os.rename(os.path.join(b, "elm.json"), os.path.join(b, "ficus.json"))
        project(exe, env, b, "ficus.json")
        mixed(exe, env, copy("B", "B2"))
        project_errors(exe, env, copy("A", "A2"))
        killed(exe, env, copy("B", "B3"))
    finally:
        if a.keep:
            print("kept " + work)
        else:
            shutil.rmtree(work, ignore_errors=True)
    print("lsp: %d checks, %d failed" % (checks, failed))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
