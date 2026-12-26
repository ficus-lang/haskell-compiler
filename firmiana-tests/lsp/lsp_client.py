#!/usr/bin/env python3
"""L1, L2 (docs/notes/L1.md, L2.md): a scripted client of `fmn lsp`.

  lsp_client.py --elm BIN [--elm-home DIR] [--keep] [--answers OUT] [--same-as FILE]      (BIN: a name in bin/ or a path)
  lsp_client.py --elm fmn.exe --wine --quick      L5: Windows under wine: initialize, a diagnostic, a hover

Works on copies of projects/A (plain Elm) and projects/B (.elm and .fmn, the ELMEXT-1 projects) in a new directory under TMPDIR, with a
fresh copy of elm-home-difftest/0.19.3 as FIRMIANA_HOME.  Diagnostics are compared with `make --report=json` of the same build, the regions
mapped here to UTF-16 positions.  Prints ok/FAIL lines and `lsp: N checks, M failed`; exit 1 on a failure.

L5: every answer the checks look at (replies, the diagnostics of each `firmiana/sync`, single messages) is kept in order; --answers
writes them as JSON (the scratch directory as <WORK>, times as N ms), --same-as compares them with such a file (one more check), so
the Haskell and the self-hosted server can be compared.
"""
import argparse, json, os, queue, re, shutil, signal, subprocess, sys, tempfile, threading, time, urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
W = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))     # the workspace

checks = failed = 0
ANSWERS = []            # L5: what the checks saw, in order
WINE = False            # L5: the server is fmn.exe under wine: its paths are Z:\...


def check(name, ok, detail=""):
    global checks, failed
    checks += 1
    if ok:
        print("ok   " + name)
    else:
        failed += 1
        print("FAIL " + name + (("\n     " + str(detail)[:2000]) if detail != "" else ""))


def uri(path):
    return ("file:///Z:" if WINE else "file://") + urllib.parse.quote(path)


class Server:
    def __init__(self, exe, env, cwd, wrap=()):
        self.p = subprocess.Popen(list(wrap) + (["wine"] if WINE else []) + [exe, "lsp", "--stdio"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, env=env, cwd=cwd)
        self.inbox = queue.Queue()
        self.pending = []               # messages that came before the reply that request() waited for
        self.texts = queue.Queue()
        self.logs = []                  # window/logMessage texts, in order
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
            body = out.read(length).decode("utf-8")
            message = json.loads(body)
            if message.get("method") == "window/logMessage":
                self.logs.append(message["params"]["message"])
                continue
            self.texts.put(body)
            self.inbox.put(message)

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
        ident = self.ident
        self.raw(self.frame({"jsonrpc": "2.0", "id": ident, "method": method, "params": params}))
        while True:
            m = self.incoming(120)
            if m is None or (m.get("id") == ident and "method" not in m):
                ANSWERS.append({method: m})
                return m
            self.pending.append(m)

    def incoming(self, timeout):
        try:
            return self.inbox.get(timeout=timeout)
        except queue.Empty:
            return None

    def get(self, timeout):
        return self.pending.pop(0) if self.pending else self.incoming(timeout)

    def logged(self, needle):
        return [m for m in self.logs if needle in m]

    def raw_reply(self):
        """the next reply as written"""
        try:
            return self.texts.get(timeout=60)
        except queue.Empty:
            return None

    def receive(self, timeout=120):
        m = self.get(timeout)
        ANSWERS.append({"receive": m})
        return m

    def diagnostics(self):
        """the notifications until no check runs, {uri: list}: `firmiana/sync` is answered then"""
        self.ident += 1
        marker = self.ident
        self.raw(self.frame({"jsonrpc": "2.0", "id": marker, "method": "firmiana/sync", "params": {}}))
        found = {}
        while True:
            m = self.get(120)
            if m is None:
                found = {"?": "no answer"}
            if m is None or m.get("id") == marker:
                ANSWERS.append({"diagnostics": found})
                return found
            if m.get("method") == "textDocument/publishDiagnostics":
                found[m["params"]["uri"]] = m["params"]["diagnostics"]

    def change(self, path, text):
        self.notify("textDocument/didChange", {"textDocument": {"uri": uri(path), "version": 2}, "contentChanges": [{"text": text}]})

    def close(self, path):
        self.notify("textDocument/didClose", {"textDocument": {"uri": uri(path)}})

    def actions(self, path, line):
        r = self.request("textDocument/codeAction", {"textDocument": {"uri": uri(path)}, "context": {"diagnostics": []},
                         "range": {"start": {"line": line, "character": 0}, "end": {"line": line, "character": 0}}})
        return (r or {}).get("result")

    def initialize(self, options=None):
        # the numbers and the escaped slash are what a real client may send
        return self.request("initialize", {"processId": None, "rootUri": None, "capabilities": {"x": [-1, 1.5, 2e3, True]},
                                          "initializationOptions": options})

    def open(self, path):
        self.notify("textDocument/didOpen",
                    {"textDocument": {"uri": uri(path), "languageId": "elm", "version": 1, "text": read(path)}})

    def save(self, path):
        self.notify("textDocument/didSave", {"textDocument": {"uri": uri(path)}, "text": read(path)})

    def symbols(self, path):
        return self.request("textDocument/documentSymbol", {"textDocument": {"uri": uri(path)}})

    def query(self, method, path, needle, nth=0, offset=0):
        return self.request("textDocument/" + method,
                            {"textDocument": {"uri": uri(path)}, "position": position(read(path), needle, nth, offset)})

    def hover(self, path, needle, nth=0, offset=0):
        r = self.query("hover", path, needle, nth, offset)
        result = (r or {}).get("result")
        return result["contents"]["value"] if result else None

    def goto(self, path, needle, nth=0, offset=0):
        r = self.query("definition", path, needle, nth, offset)
        return (r or {}).get("result")

    def stop(self):
        answer = self.request("shutdown", None)
        self.notify("exit", None)
        return answer, self.p.wait(timeout=30)


def position(text, needle, nth=0, offset=0):
    """the LSP position of the nth occurrence (from 0) of needle, plus offset code points; UTF-16 units"""
    at = -1
    for _ in range(nth + 1):
        at = text.index(needle, at + 1)
    at += offset
    start = text.rfind("\n", 0, at) + 1
    return {"line": text.count("\n", 0, at), "character": len(text[start:at].encode("utf-16-le")) // 2}


def target(result):
    """(file name, line from 0, start character, end character) of a definition"""
    if not result:
        return None
    r = result["range"]
    return (os.path.basename(urllib.parse.unquote(result["uri"])), r["start"]["line"], r["start"]["character"], r["end"]["character"])


def at(path, needle, nth=0, offset=0, length=None):
    """what `target` gives for the name at needle"""
    p = position(read(path), needle, nth, offset)
    name = needle[offset:] if length is None else None
    size = length if length is not None else len(name)
    return (os.path.basename(path), p["line"], p["character"], p["character"] + size)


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
                "severity": 1, "code": pr["title"], "source": "firmiana", "message": flat(pr["message"])})
    return found


def nonempty(found):
    """the errors (severity 1); hints are checked by their own tests"""
    errors = {k: [d for d in v if d["severity"] == 1] for k, v in found.items()}
    return {k: v for k, v in errors.items() if v}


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
    """open, break, fix; the same checks for elm.json and firmiana.json"""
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
    main, shapes = os.path.join(src, "Main.elm"), os.path.join(src, "Shapes.fmn")
    s = Server(exe, env, "/")
    s.initialize()
    s.open(main)
    s.diagnostics()
    good = read(shapes)
    write(shapes, good.replace("\"Area: \" ++ String.fromInt total", "\"Area: \" ++ total"))
    s.save(main)
    got = s.diagnostics()
    want = make_report(exe, env, root, [main])
    check("mixed: an error in an imported .fmn goes to the .fmn", list(want) == [uri(shapes)] and nonempty(got) == want, (got, want))

    s.open(shapes)
    got = s.diagnostics()
    want = make_report(exe, env, root, [shapes, main])
    check("mixed: opening the .fmn reports the same", nonempty(got) == want, (got, want))

    write(shapes, good)
    s.save(shapes)
    got = s.diagnostics()
    check("mixed: the fix clears both open files", got == {uri(shapes): [], uri(main): []}, got)

    r = s.symbols(shapes)
    found = r.get("result", []) if r else []
    check("symbols: a .fmn module with a where block, Vector and Word8",
          names(found) == [("Shape", 10, [("Square", 22, []), ("area", 6, [])]), ("sides", 13, []), ("summary", 12, [])], r)
    check("symbols: ranges hold their names", bool(found) and ranges_ok(found), r)
    r = s.symbols(main)
    found = r.get("result", []) if r else []
    check("symbols: an .elm module",
          names(found) == [("Msg", 10, [("Increment", 22, []), ("Decrement", 22, [])]),
                           ("main", 13, []), ("update", 12, []), ("view", 12, [])], r)
    check("symbols: the name's position", bool(found) and found[0]["selectionRange"]["start"] == {"line": 9, "character": 5}, found[:1])

    other = os.path.join(src, "Other.fmn")
    write(other, "module Other exposing (..)\n\n\ntype alias P =\n    { x : Int }\n\n\nsize : Int\nsize =\n    1\n")
    r = s.symbols(other)
    check("symbols: a file that is not open is read; a record alias", r and names(r.get("result", [])) == [("P", 23, []), ("size", 13, [])], r)
    write(other, "module Other exposing (..)\n\nf = (\n")
    r = s.symbols(other)
    check("symbols: a broken declaration is listed", r and names(r.get("result", [])) == [("f", 13, [])], r)
    write(other, "module Other exposing (\n\nf = 1\n")
    r = s.symbols(other)
    check("symbols: a module with a broken header has none", r and r.get("result") == [], r)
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
    s = Server(exe, dict(env, FIRMIANA_LSP_CHILD_WAIT="1"), "/")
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
    r = s.query("hover", main, "update = update", offset=9)
    check("child: no index after a killed child: hover is null", r is not None and r.get("result") is None, r)
    answer, code = s.stop()
    check("child: and stops cleanly", code == 0, code)


EXTRA = """

greet : String -> String
greet who =
    "h\u00e9llo \U0001F389 " ++ who ++ String.fromInt (String.length "\u00fc") ++ tail who


{-| The last part.
-}
tail : String -> String
tail word =
    let
        wrap w =
            { first = w, second = 1 }

        { first, second } =
            wrap word
    in
    case ( first, second ) of
        ( text, 1 ) ->
            (\\( l, r ) -> l) ( text, text )

        _ ->
            first
"""


def fence(text):
    return "```elm\n" + text + "\n```"


def answers(exe, env, root, label, mixed_project):
    """L2: hover and definition on the ELMEXT-1 projects"""
    src = os.path.join(root, "src")
    main, counter = os.path.join(src, "Main.elm"), os.path.join(src, "Counter.elm")
    write(counter, read(counter).replace("exposing (describe, step)", "exposing (describe, greet, step)")
          .replace("step : Int", "{-| Add delta to the count.\n-}\nstep : Int") + EXTRA)
    s = Server(exe, env, "/")
    s.initialize()
    s.open(main)
    s.diagnostics()
    s.open(counter)
    got = s.diagnostics()
    check(label + ": the projects with the extra definitions check", not nonempty(got), got)

    def hover(name, path, needle, want, nth=0, offset=0):
        got = s.hover(path, needle, nth, offset)
        check(label + ": hover " + name, got == want, (got, want))

    def goto(name, path, needle, want, nth=0, offset=0):
        got = target(s.goto(path, needle, nth, offset))
        check(label + ": definition " + name, got == want, (got, want))

    hover("an imported name with its doc", main, "Counter.step 1", fence("step : Int -> Int -> Int") + "\n\nAdd delta to the count.", offset=8)
    goto("in another module", main, "Counter.step 1", at(counter, "step delta", length=4), offset=8)
    hover("a local argument", main, "1 count", fence("count : Int"), offset=2)
    goto("a local argument", main, "1 count", at(main, "update msg count", offset=11, length=5), offset=2)
    hover("a top-level name", main, "update = update", fence("update : Msg -> Int -> Int"), offset=9)
    goto("a top-level name", main, "update = update", at(main, "update msg count", length=6), offset=9)
    hover("a constructor in a pattern", main, "        Increment ->", fence("Increment : Msg"), offset=8)
    goto("a constructor in a pattern", main, "        Increment ->", at(main, "= Increment", offset=2, length=9), offset=8)
    goto("a constructor used", main, "onClick Decrement", at(main, "| Decrement", offset=2, length=9), offset=8)
    got = s.hover(main, "div []", 0)
    check(label + ": hover a package function, with its type and doc",
          got is not None and got.startswith("```elm\ndiv :") and "Html msg" in got and len(got) > 80, got)
    got = target(s.goto(main, "div []"))
    check(label + ": definition into a package module", got is not None and got[0] == "Html.elm", got)
    got = target(s.goto(main, "String.fromInt" if "String.fromInt" in read(main) else "Browser.sandbox", offset=8))
    check(label + ": definition of a second package name", got is not None and got[0] == "Browser.elm", got)

    # the non-ASCII line: positions in UTF-16 (an emoji is two units)
    hover("after an emoji", counter, "++ who ++", fence("who : String"), offset=3)
    goto("after an emoji", counter, "++ who ++", at(counter, "greet who", offset=6, length=3), offset=3)
    hover("a name used before its definition, doc", counter, "++ tail who", fence("tail : String -> String") + "\n\nThe last part.", offset=3)
    r = s.query("hover", counter, "++ who ++", offset=3)
    check(label + ": the hover range is in UTF-16",
          r["result"]["range"]["start"] == position(read(counter), "++ who ++", offset=3), r)

    hover("a let function", counter, "wrap w =", fence("wrap : a -> { first : a, second : number }"))
    hover("a let function at a use: the instance", counter, "wrap word", fence("wrap : String -> { first : String, second : number }"))
    goto("a let function", counter, "wrap word", at(counter, "wrap w =", length=4))
    hover("a destructured field", counter, "( first, second ) of", fence("first : String"), offset=2)
    goto("a destructured field", counter, "( first, second ) of", at(counter, "{ first, second }", offset=2, length=5), offset=2)
    hover("a case pattern variable", counter, "( text, text )", fence("text : String"), offset=2)
    goto("a case pattern variable", counter, "( text, text )", at(counter, "( text, 1 )", offset=2, length=4), offset=2)
    hover("a lambda argument", counter, "-> l)", fence("l : String"), offset=3)
    check(label + ": hover on nothing is null", s.hover(counter, "module") is None and s.goto(counter, "module") is None)

    if mixed_project:
        shapes = os.path.join(src, "Shapes.fmn")
        hover("a .fmn export", main, "Shapes.summary", fence("summary : Int -> String"), offset=7)
        goto("a .fmn export", main, "Shapes.summary", at(shapes, "summary extra", length=7), offset=7)
        s.open(shapes)
        s.diagnostics()
        hover("a where member in .fmn", shapes, "Shape.area (", fence("Shape.area : Shape -> Int"), offset=6)
        goto("a .fmn local", shapes, "* side", at(shapes, "(Square side)", offset=8, length=4), offset=2)

    # a syntax error: the last good index answers, marked stale
    good = read(counter)
    write(counter, good.replace("count + delta", "count + delta )"))
    s.save(counter)
    s.diagnostics()
    check(label + ": nothing to say inside the broken declaration",
          s.query("hover", counter, "count + delta", offset=8)["result"] is None)
    r = s.query("hover", counter, "wrap w =")["result"]
    check(label + ": a declaration beside it is not stale", r is not None and r["stale"] is False, r)
    write(counter, good)
    s.save(counter)
    s.diagnostics()
    write(counter, good.replace("module Counter exposing (", "module Counter exposing ((", 1))
    s.save(counter)
    s.diagnostics()
    r = s.query("hover", counter, "count + delta", offset=8)["result"]
    check(label + ": after a header error the answer is stale", r is not None and r["stale"] is True
          and r["contents"]["value"] == fence("delta : Int") + "\n\n_stale: the file changed since the last successful check_", r)
    r = s.goto(counter, "count + delta", offset=8)
    check(label + ": a stale definition", r is not None and r["stale"] is True, r)
    write(counter, good)
    s.save(counter)
    s.diagnostics()
    r = s.query("hover", counter, "count + delta", offset=8)["result"]
    check(label + ": fixed: not stale", r is not None and r["stale"] is False, r)
    s.stop()


def ids(exe, env):
    """L2: every id comes back exactly as it was sent"""
    s = Server(exe, env, "/")
    sent = ['"abc"', '"a\\"b\\u00e9"', "-7", "0", "9007199254740993", "18446744073709551616", '"12"', "1.5"]
    for ident in sent:
        body = ('{"jsonrpc":"2.0","params":{"id":5},"method":"test/none","id": %s}' % ident).encode()
        s.raw(b"Content-Length: %d\r\n\r\n" % len(body) + body)
        got = s.raw_reply()
        check("ids: " + ident, got is not None and ('"id": ' + ident) in got.replace('"id":' + ident, '"id": ' + ident), got)
    s.p.kill()


def l2r(exe, env, root):
    """L2-R (docs/notes/L2-REVIEW.md): the review's cases, on projects/R; a check named `Xn` is for finding Xn"""
    src = os.path.join(root, "src")
    probe, helper, ext, crlf = (os.path.join(src, n) for n in ("Probe.elm", "Helper.elm", "Ext.fmn", "Crlf.elm"))
    s = Server(exe, env, "/")
    s.initialize()
    for path in (probe, ext, crlf):
        s.open(path)
        got = s.diagnostics()
    check("l2r: the project checks", not nonempty(got), got)

    def hover(name, path, needle, want, nth=0, offset=0):
        got = s.hover(path, needle, nth, offset)
        check("l2r: " + name, got == want, (got, want))

    def goto(name, path, needle, want, nth=0, offset=0):
        got = target(s.goto(path, needle, nth, offset))
        check("l2r: " + name, got == want, (got, want))

    # wrong answers
    hover("W1 a flex variable does not take the name of a rigid one", probe, "g y", fence("g : b -> ( b, a )"))
    hover("W4 a record field after a comment that holds its name", probe, "x } =", fence("x : number"))
    goto("W4 its definition", probe, "x + y", at(probe, "x } =", length=1))
    hover("W4 a field name that starts a non-ASCII field name", probe, "na }", fence("na : appendable"))
    goto("W4 its definition", probe, "++ na", at(probe, "na }", length=2), offset=3)
    goto("W5 a constructor with its type's name", probe, 'Id "a"', at(helper, "= Id", offset=2, length=2))

    # missing answers
    got = s.hover(probe, "pair x y")
    check("l2r: M1 a doc comment that holds {- -}", got is not None and "Make a pair." in got, got)
    got = s.hover(probe, "    Green", offset=4)
    check("l2r: M2 a constructor has its type's doc", got is not None and "The colors." in got, got)

    # cosmetic
    hover("C1 a polymorphic local at its use", probe, "same 1", fence("same : Int -> Int"))
    check("l2r: C2 the module qualifier is not the name", s.hover(probe, "H.helper") is None)

    # answers that are right
    hover("an unannotated top-level", probe, "plain n", fence("plain : number -> number"))
    hover("a rigid argument", probe, "pair x y", fence("x : a"), offset=5)
    hover("the record of an update", probe, "rec |", fence("rec : { r | count : Int }"))
    goto("the record of an update", probe, "rec |", at(probe, "bump rec", offset=5, length=3))
    goto("exposing (..)", probe, "(helper 1", at(helper, "helper n", length=6), offset=1)
    goto("an alias", probe, "H.helper", at(helper, "helper n", length=6), offset=2)
    hover("after two emoji", probe, "word ++ \"", fence("word : String"))
    hover("a where member", ext, "Box.width", fence("Box.width : Box -> Int") + "\n\nThe width.", offset=4)
    goto("a where member", ext, "Box.width", at(ext, "width (Box w)", length=5), offset=4)
    hover("a Vector of a sized int", ext, "bytes\n", fence("bytes : Vector Word8"))
    hover("a sized int lambda argument", ext, "b acc", fence("b : Word8"))
    hover("a constructor in a .fmn pattern", ext, "Box w)", fence("Box : Int -> Box"))
    hover("CRLF and an emoji", crlf, "s ++ s", fence("s : String"), offset=5)
    goto("CRLF and an emoji", crlf, "s ++ s", at(crlf, "shout s", offset=6, length=1), offset=5)

    # W2: an unsaved edit. One line more at the top of the buffer.
    text = read(probe)
    new = "-- a note\n" + text
    s.change(probe, new)
    r = s.request("textDocument/hover", {"textDocument": {"uri": uri(probe)}, "position": position(new, "pair x y =")})
    result = (r or {}).get("result")
    check("l2r: W2 unsaved buffer, a definition: pair, or marked stale",
          result is not None and (result["stale"] or result["contents"]["value"].startswith(fence("pair :")[:-4])), r)
    r = s.request("textDocument/definition", {"textDocument": {"uri": uri(probe)}, "position": position(new, "x, y )", offset=0)})
    result = (r or {}).get("result")
    moved = position(new, "pair x y =", offset=5)
    check("l2r: W2 unsaved buffer: positions follow the added line", result is not None and result["stale"] is True
          and result["range"]["start"] == moved, (r, moved))
    # the type name `String` in `emoji : String -> String`: the index has `word` of the next line there
    r = s.request("textDocument/hover", {"textDocument": {"uri": uri(probe)}, "position": position(new, "emoji : String", offset=8)})
    result = (r or {}).get("result")
    check("l2r: W2 unsaved buffer, a type name: no answer, or marked stale",
          result is None or result["stale"] is True, r)

    # W3: a dependency changes so that the module no longer checks: its index is kept and the file on disk is the same
    s.change(probe, text)
    s.open(helper)
    s.diagnostics()
    old = read(helper)
    write(helper, old.replace("helper : Int -> Int\nhelper n =\n    n + 1", "helper : String -> String\nhelper n =\n    n"))
    s.save(helper)
    got = s.diagnostics()
    check("l2r: the dependency change breaks Probe", len(got.get(uri(probe), [])) > 0, got)
    r = s.query("hover", probe, "(helper 1", offset=1)
    check("l2r: W3 the kept index is marked stale", r is not None and r["result"] is not None and r["result"]["stale"] is True, r)
    write(helper, old)
    s.save(helper)
    s.diagnostics()
    r = s.query("hover", probe, "(helper 1", offset=1)
    check("l2r: W3 fixed: not stale", r is not None and r["result"] is not None and r["result"]["stale"] is False, r)
    s.stop()


def child_of(server, other=None):
    """the pid of the check child, once there is one that is not `other`"""
    for _ in range(600):
        pids = [p for p in children(server.p.pid) if p != other]
        if pids:
            return pids[0]
        time.sleep(0.05)
    return None


def timeouts(exe, env, root):
    main = os.path.join(root, "src", "Main.elm")
    s = Server(exe, dict(env, FIRMIANA_LSP_CHILD_WAIT="1"), "/")
    s.initialize({"checkTimeout": 2})
    begin = time.monotonic()
    s.open(main)
    pid = child_of(s)
    got = s.diagnostics()
    took = time.monotonic() - begin
    d = got.get(uri(main), [])
    check("timeout: a hung check is one diagnostic", len(d) == 1 and d[0]["code"] == "CHECK TIMED OUT" and "2 s" in d[0]["message"], got)
    check("timeout: after the set time, and the child is gone", 1.5 < took < 20 and pid is not None
          and not os.path.exists("/proc/%d" % pid), (took, pid))
    check("timeout: it is logged", s.logged("did not finish within 2 s"), s.logs)
    r = s.symbols(main)
    check("timeout: the server goes on", r and len(r.get("result", [])) > 0, r)
    s.stop()


def cancelling(exe, env, root):
    main = os.path.join(root, "src", "Main.elm")
    s = Server(exe, dict(env, FIRMIANA_LSP_CHILD_WAIT="1"), "/")
    s.initialize({"checkTimeout": 3})
    s.open(main)
    first = child_of(s)
    r = s.symbols(main)
    check("cancel: requests are answered while a check runs", r and len(r.get("result", [])) > 0, r)
    s.save(main)
    second = child_of(s, first)
    check("cancel: a newer save ends the older check and starts one", first is not None and second is not None
          and not os.path.exists("/proc/%d" % first), (first, second, children(s.p.pid)))
    got = s.diagnostics()
    d = got.get(uri(main), [])
    check("cancel: only the newer check reports", len(d) == 1 and d[0]["code"] == "CHECK TIMED OUT", got)
    check("cancel: it is logged", len(s.logged("cancelled the older check")) == 1, s.logs)
    s.save(main)
    third = child_of(s, second)
    answer, code = s.stop()
    time.sleep(0.2)
    check("cancel: shutdown ends a running check", code == 0 and third is not None and not os.path.exists("/proc/%d" % third), (code, third))


def logging(exe, env, root):
    main = os.path.join(root, "src", "Main.elm")
    s = Server(exe, env, "/")
    s.initialize()
    s.notify("initialized", {})
    s.open(main)
    s.diagnostics()
    check("log: the start", s.logged("fmn lsp: started"), s.logs)
    check("log: each check with its time", [m for m in s.logged("fmn lsp: checked ") if re.search(r"1 file\(s\), \d+ ms$", m)], s.logs)
    s.stop()


def closed(exe, env, root):
    """diagnostics of a closed file"""
    src = os.path.join(root, "src")
    main, extra = os.path.join(src, "Main.elm"), os.path.join(src, "Extra.elm")
    write(extra, "module Extra exposing (x)\n\n\nx : Int\nx =\n    \"no\"\n")
    s = Server(exe, env, "/")
    s.initialize()
    s.open(extra)
    got = s.diagnostics()
    check("closed: an error", len(nonempty(got).get(uri(extra), [])) == 1, got)
    s.close(extra)
    s.open(main)
    got = s.diagnostics()
    check("closed: a check of another file keeps its error", len(nonempty(got).get(uri(extra), [])) == 1, got)
    os.remove(extra)
    s.notify("workspace/didChangeWatchedFiles", {"changes": [{"uri": uri(extra), "type": 3}]})
    got = s.diagnostics()
    check("closed: deleting the file clears it", got == {uri(extra): []}, got)
    s.save(main)
    got = s.diagnostics()
    check("closed: and it stays gone", got == {uri(main): []}, got)
    s.stop()


def symbol_cache(exe, env, root):
    main = os.path.join(root, "src", "Main.elm")
    s = Server(exe, env, "/")
    s.initialize()
    s.open(main)
    s.diagnostics()
    good = s.symbols(main)["result"]
    s.change(main, read(main) + "\nadded =\n    1\n")
    now = s.symbols(main)["result"]
    check("symbols: of the open buffer, not yet saved", [n[0] for n in names(now)] == [n[0] for n in names(good)] + ["added"], names(now))
    s.change(main, read(main) + "\nbroken = (\n")
    kept = s.symbols(main)["result"]
    check("symbols: a broken declaration keeps its entry", [n[0] for n in names(kept)][-1] == "broken"
          and names(kept)[:-1] == names(good), names(kept))
    s.change(main, read(main).replace("module Main exposing (main)", "module Main exposing (main"))
    check("symbols: a broken header keeps the last good ones", s.symbols(main)["result"] == kept, names(s.symbols(main)["result"]))
    s.stop()


UNANNOTATED = """module Main exposing (..)

import Html exposing (text)


{-| Doc.
-}
double n =
    n * 2


shout who =
    who ++ "!"


pairUp a b =
    ( a, b )


type Shape
    = Square Int


area shape =
    case shape of
        Square side ->
            side * side


main =
    text (shout (String.fromInt (double (area (Square 2)))))
"""


def apply_edits(text, edits):
    """edits that insert at the start of lines"""
    lines = text.split("\n")
    for e in sorted(edits, key=lambda e: -e["range"]["start"]["line"]):
        assert e["range"]["start"] == e["range"]["end"] and e["range"]["start"]["character"] == 0, e
        lines.insert(e["range"]["start"]["line"], e["newText"].rstrip("\n"))
    return "\n".join(lines)


def missing(exe, env, root):
    """the hints for missing annotations and the code action that adds one"""
    main = os.path.join(root, "src", "Main.elm")
    write(main, UNANNOTATED)
    s = Server(exe, env, "/")
    s.initialize()
    s.open(main)
    got = s.diagnostics()
    hints = got.get(uri(main), [])
    check("hints: one for each definition without annotation", sorted(d["message"].split("`")[1] for d in hints)
          == ["area", "double", "main", "pairUp", "shout"] and all(d["severity"] == 3 for d in hints), got)
    edits = []
    for d in hints:
        found = s.actions(main, d["range"]["start"]["line"])
        check("hints: an action for " + d["message"].split("`")[1], found and len(found) == 1
              and found[0]["title"] == "Add type annotation", found)
        edits += found[0]["edit"]["changes"][uri(main)] if found else []
    check("hints: each range is the whole name", all(
        d["range"]["start"]["character"] == 0 and d["range"]["end"]["line"] == d["range"]["start"]["line"]
        and d["range"]["end"]["character"] == len(d["message"].split("`")[1]) for d in hints), hints)
    check("hints: no action on another line", s.actions(main, 2) == [])
    # L5: hints and actions of the buffer, before a save
    def line_of(text, start):
        return text.split("\n").index(start)

    def inserted_at(found):
        return found[0]["edit"]["changes"][uri(main)][0]["range"]["start"]["line"] if found and len(found) == 1 else None

    s.change(main, "\n" + UNANNOTATED)
    found = s.actions(main, 8)
    check("hints: an action on a line that moved in the buffer", inserted_at(found) == 8, found)
    s.change(main, UNANNOTATED.replace("    n * 2", "    n * 3"))
    check("hints: no action for a definition that was edited", s.actions(main, 7) == [])
    s.change(main, UNANNOTATED)
    s.diagnostics()
    typed = UNANNOTATED.replace("double n =", "double : Int -> Int\ndouble n =")
    s.change(main, typed)
    got = s.diagnostics()
    shown = got.get(uri(main), [])
    check("hints: the annotation in the buffer takes its hint away before a save",
          sorted(d["message"].split("`")[1] for d in shown) == ["area", "main", "pairUp", "shout"], got)
    shout = [d for d in shown if "`shout`" in d["message"]]
    check("hints: the others are on their lines of the buffer", shout and shout[0]["range"]["start"]["line"] == line_of(typed, "shout who ="),
          shout)
    check("hints: no action for the annotated definition", s.actions(main, line_of(typed, "double n =")) == [])
    found = s.actions(main, line_of(typed, "shout who ="))
    check("hints: an action below the typed annotation", inserted_at(found) == line_of(typed, "shout who ="), found)
    s.change(main, UNANNOTATED)
    got = s.diagnostics()
    check("hints: back when the annotation is taken away",
          sorted(d["message"].split("`")[1] for d in got.get(uri(main), [])) == ["area", "double", "main", "pairUp", "shout"], got)
    annotated = apply_edits(UNANNOTATED, edits)
    write(main, annotated)
    s.change(main, annotated)
    s.save(main)
    got = s.diagnostics()
    check("hints: the inserted annotations check and clear the hints", got == {uri(main): []}, (got, annotated))
    write(main, UNANNOTATED)
    s.change(main, UNANNOTATED)
    s.save(main)
    s.diagnostics()
    s.close(main)
    got = s.diagnostics()
    check("hints: closing the file clears them", got == {uri(main): []}, got)
    s.stop()

    s = Server(exe, env, "/")
    s.initialize({"missingAnnotation": False})
    s.open(main)
    got = s.diagnostics()
    check("hints: off by the setting", got == {uri(main): []}, got)
    s.stop()


BEFORE_RECOVERY = """module Main exposing (main)

import Counter
import Html exposing (text)


type Shape
    = Square Int
    | Round Int


{-| Doc of area. -}
area : Shape -> Int
area shape =
    case shape of
        Square side ->
            side * side

        Round r ->
            r * r


double : Int -> Int
double n =
    n * 2


label : Int -> String
label n =
    Counter.describe n


total : Int
total =
    double (area (Square 2))


main =
    text (label total)
"""


def titles(got, path):
    """(title, line from 0) of the errors of a file"""
    return sorted((d["message"].split("\n")[0], d["range"]["start"]["line"]) for d in got.get(uri(path), []) if d["severity"] == 1)


def line_of(text, needle):
    return text[:text.index(needle)].count("\n")


def error_lines(got, path):
    return sorted(d["range"]["start"]["line"] for d in got.get(uri(path), []) if d["severity"] == 1)


def good_below(s, main, label):
    """hover and definition in the declarations below the broken ones"""
    got = s.query("hover", main, "text (label total)", offset=6)["result"]
    check(label + ": hover below, not stale", got and got["contents"]["value"].startswith("```elm\nlabel : Int -> String")
          and got["stale"] is False, got)
    got = target(s.goto(main, "text (label total)", offset=12))
    check(label + ": definition below", got is not None and got[1] == line_of(read(main), "total =\n"), got)


def recovery(exe, env, root):
    """L4: a module with declarations that do not parse"""
    main = os.path.join(root, "src", "Main.elm")
    one = BEFORE_RECOVERY.replace("    n * 2\n", "    n * )\n")
    two = one.replace("            side * side\n", "            side * )\n")
    three = two.replace("    Counter.describe n\n", "    Counter.describe n )\n")
    at_ = lambda text, needle: line_of(text, needle)
    broken = {1: [at_(one, "n * )")], 2: [at_(two, "side * )"), at_(two, "n * )")],
              3: [at_(three, "side * )"), at_(three, "n * )"), at_(three, "describe n )")]}

    write(main, one)          # the first check of a fresh project: nothing is built yet
    s = Server(exe, env, "/")
    s.initialize()
    s.open(main)
    got = s.diagnostics()
    for count, text in ((1, one), (2, two), (3, three)):
        if count > 1:
            write(main, text)
            s.change(main, text)
            s.save(main)
            got = s.diagnostics()
        label = "recovery %d broken" % count
        check(label + ": one error for each, no other", error_lines(got, main) == broken[count], titles(got, main))
        if count == 1:
            want = make_report(exe, env, root, [main])
            check(label + ": the message is that of make", want and nonempty(got) == want, (got, want))
        if count < 3:
            good_below(s, main, label)
        hover = s.hover(main, "double (area", 0)
        check(label + ": hover on a broken name shows its annotation", hover is not None
              and hover.startswith("```elm\ndouble : Int -> Int"), hover)
    check("recovery: the partial index is logged", s.logged("partial index of"), s.logs)
    names_ = [n[0] for n in names(s.symbols(main)["result"])]
    check("recovery: symbols list every declaration", all(n in names_ for n in ("Shape", "area", "double", "label", "total", "main")), names_)

    typed = one.replace("total =\n    double (area (Square 2))", "total =\n    double \"x\"")
    write(main, typed)
    s.change(main, typed)
    s.save(main)
    got = s.diagnostics()
    check("recovery: the type errors of the good declarations too",
          error_lines(got, main) == sorted([at_(typed, "n * )"), at_(typed, "double \"x\"") ]), titles(got, main))
    got = s.hover(main, "text (label total)", offset=6)
    check("recovery: hover beside a type error", got is not None and got.startswith("```elm\nlabel : "), got)

    bad_type = BEFORE_RECOVERY.replace("    | Round Int\n", "    | Round (\n")
    write(main, bad_type)
    s.change(main, bad_type)
    s.save(main)
    got = s.diagnostics()
    check("recovery: a broken type that good code uses: one error", len(error_lines(got, main)) == 1, titles(got, main))
    good_below(s, main, "recovery: broken type")
    got = s.hover(main, "double (area", offset=8)
    check("recovery: hover a user of the broken type", got is not None and got.startswith("```elm\narea : Shape -> Int"), got)

    write(main, BEFORE_RECOVERY)
    s.change(main, BEFORE_RECOVERY)
    s.save(main)
    got = s.diagnostics()
    check("recovery: the fix clears all", not nonempty(got), got)
    header = BEFORE_RECOVERY.replace("module Main exposing (main)", "module Main exposing (main")
    write(main, header)
    s.change(main, header)
    s.save(main)
    got = s.diagnostics()
    want = make_report(exe, env, root, [main])
    check("recovery: a broken header: the one error of make", want and nonempty(got) == want, (got, want))
    got = s.query("hover", main, "text (label total)", offset=6)["result"]
    check("recovery: a broken header: the last good index, stale", got and got["stale"] is True, got)
    s.stop()


FMN_BROKEN = """module Shapes exposing (Shape(..), summary)


type Shape
    = Square Int
    where
        area : Shape -> Int
        area (Square side) =
            side * )


type alias Pair =
    { a : Int }


first : Pair -> Int
first p =
    p.a


summary : Int -> String
summary extra =
    String.fromInt (first { a = extra } + Shape.area (Square 1))
"""


def recovery_fmn(exe, env, root):
    shapes = os.path.join(root, "src", "Shapes.fmn")
    write(shapes, FMN_BROKEN)
    s = Server(exe, env, "/")
    s.initialize()
    s.open(shapes)
    got = s.diagnostics()
    check("recovery .fmn: a broken `where` block: one error", error_lines(got, shapes) == [line_of(FMN_BROKEN, "side * )")],
          titles(got, shapes))
    got = s.hover(shapes, "first { a")
    check("recovery .fmn: hover below", got is not None and got.startswith("```elm\nfirst : Pair -> Int"), got)
    got = target(s.goto(shapes, "first { a"))
    check("recovery .fmn: definition", got is not None and got[1] == line_of(FMN_BROKEN, "first p ="), got)
    s.stop()


LARGE = os.path.join(W, "corpus", "apps", "elm-spa-example-master")


def large(exe, env, work):
    """L2: a larger project; also the times of a hover, a definition and a check (median of 20)"""
    root = os.path.join(work, "spa")
    shutil.copytree(LARGE, root, ignore=shutil.ignore_patterns("elm-stuff", "tests", "assets"))
    manifest = os.path.join(root, "elm.json")
    write(manifest, read(manifest).replace('"elm-version": "0.19.1"', '"elm-version": "0.19.3"'))
    main = os.path.join(root, "src", "Main.elm")
    s = Server(exe, env, "/")
    s.initialize()
    s.open(main)
    got = s.diagnostics()
    check("large: it checks", not nonempty(got), got)
    needle = "Home.init"
    got = s.hover(main, needle, offset=5)
    check("large: hover an imported name", got is not None and got.startswith("```elm\ninit : "), got)
    got = target(s.goto(main, needle, offset=5))
    check("large: definition in another module", got is not None and got[0] == "Home.elm", got)
    for method in ("hover", "definition"):
        times = []
        for _ in range(20):
            begin = time.monotonic()
            r = s.query(method, main, needle, offset=5)
            times.append(time.monotonic() - begin)
        times.sort()
        print("time large %s: median of 20 %.1f ms (%s)" % (method, (times[9] + times[10]) * 500, "answered" if r.get("result") else "null"))

    good = read(main)
    for label, text in (("whole", good + "\n\nextra =\n    1\n"), ("one broken declaration", good + "\n\nextra =\n    )\n")):
        times = []
        for _ in range(20):
            write(main, text)
            s.change(main, text)
            begin = time.monotonic()
            s.save(main)
            got = s.diagnostics()
            times.append(time.monotonic() - begin)
        times.sort()
        print("time large check, %s: median of 20 %.0f ms" % (label, (times[9] + times[10]) * 500))
    check("large: one broken declaration, one error", len(error_lines(got, main)) == 1, titles(got, main))
    got = s.hover(main, needle, offset=5)
    check("large: hover in a partial index", got is not None and got.startswith("```elm\ninit : "), got)
    s.stop()


def offline(exe, env, work, copy):
    """L6: a package that is not in the cache: one diagnostic on the project file, no network, firmiana.lock unchanged"""
    wrap = ["unshare", "-rn"] if shutil.which("unshare") and subprocess.run(["unshare", "-rn", "true"]).returncode == 0 else []
    closed_proxy = {} if wrap else {name: "http://127.0.0.1:9" for name in ("http_proxy", "https_proxy", "HTTPS_PROXY")}
    empty = os.path.join(work, "empty-home")
    partial = os.path.join(work, "partial-home")
    os.makedirs(empty)
    shutil.copytree(os.path.join(env["FIRMIANA_HOME"], "0.19.3"), os.path.join(partial, "0.19.3"))
    shutil.rmtree(os.path.join(partial, "0.19.3", "packages", "elm", "html"))
    lock = '{\n    "lock-version": 1,\n    "packages": {}\n}\n'
    for label, home, outline in (("empty cache", empty, "elm.json"), ("one package gone", partial, "elm.json"),
                                 ("empty cache, firmiana.json", empty, "firmiana.json")):
        root = copy("A", "OFF" + str(len(os.listdir(work))))
        if outline == "firmiana.json":
            os.rename(os.path.join(root, "elm.json"), os.path.join(root, outline))
            write(os.path.join(root, "firmiana.lock"), lock)
        src = os.path.join(root, "src")
        main, counter = os.path.join(src, "Main.elm"), os.path.join(src, "Counter.elm")
        s = Server(exe, dict(env, FIRMIANA_HOME=home, **closed_proxy), "/", wrap)
        s.initialize()
        s.open(main)
        s.open(counter)
        got = nonempty(s.diagnostics())
        found = got.get(uri(os.path.join(root, outline)), [])
        check("offline, %s: one diagnostic, on %s" % (label, outline), list(got) == [uri(os.path.join(root, outline))]
              and len(found) == 1 and found[0]["code"] == "PACKAGE NOT IN THE CACHE" and "fmn install" in found[0]["message"], got)
        if outline == "firmiana.json":
            check("offline: firmiana.lock is unchanged", read(os.path.join(root, "firmiana.lock")) == lock)
        s.stop()

    # the last good index is kept when a later check finds the package gone
    root = copy("A", "OFFK")
    main = os.path.join(root, "src", "Main.elm")
    s = Server(exe, dict(env, FIRMIANA_HOME=partial, **closed_proxy), "/", wrap)
    shutil.copytree(os.path.join(env["FIRMIANA_HOME"], "0.19.3", "packages", "elm", "html"),
                    os.path.join(partial, "0.19.3", "packages", "elm", "html"))
    s.initialize()
    s.open(main)
    good = s.diagnostics()
    before = s.hover(main, "Counter.step 1", offset=8)
    shutil.rmtree(os.path.join(partial, "0.19.3", "packages", "elm", "html"))
    shutil.rmtree(os.path.join(root, "elm-stuff"), ignore_errors=True)
    s.save(main)
    got = nonempty(s.diagnostics())
    after = s.hover(main, "Counter.step 1", offset=8)
    check("offline: the last good index still answers", not nonempty(good) and list(got) == [uri(os.path.join(root, "elm.json"))]
          and before is not None and after is not None and after.startswith(before), (good, got, before, after))
    s.stop()


def wine_quick(exe, env, root):
    """L5: fmn.exe under wine (the Windows twin: pipes, the child check, its timeout poll)"""
    main = os.path.join(root, "src", "Main.elm")
    good = read(main)
    bad = good.replace("-- broken = Counter.step", "broken = Counter.step")
    s = Server(exe, env, root)
    r = s.initialize()
    caps = (r or {}).get("result", {}).get("capabilities", {})
    check("wine: initialize answers with the capabilities", caps.get("hoverProvider") is True, r)
    s.notify("initialized", {})
    write(main, bad)
    s.open(main)
    got = s.diagnostics()
    found = [d for d in got.get(uri(main), []) if d["severity"] == 1]
    check("wine: a type error is a diagnostic on its line", len(found) == 1 and found[0]["code"] == "TYPE MISMATCH"
          and found[0]["range"]["start"]["line"] == bad.split("\n").index("broken = Counter.step \"one\" 0"), got)
    write(main, good)
    s.change(main, good)
    s.save(main)
    got = s.diagnostics()
    check("wine: fixed, the error is gone", got == {uri(main): []}, got)
    hover = s.hover(main, "Counter.step 1", offset=8)
    check("wine: hover of an imported name", hover is not None and "step : Int -> Int -> Int" in hover, hover)
    answer, code = s.stop()
    check("wine: shutdown and exit", code == 0, (answer, code))


def normalized(work, home):
    """the answers as JSON text without what differs from run to run"""
    text = json.dumps(ANSWERS, indent=1, ensure_ascii=False, sort_keys=True)
    for path, name in ((home, "<HOME>"), (work, "<WORK>")):
        text = text.replace(urllib.parse.quote(path), name).replace(path, name)
    return re.sub(r"\b\d+ ms\b", "N ms", text)


def same_as(a, work, home):
    text = normalized(work, home)
    if a.answers:
        with open(a.answers, "w", encoding="utf-8") as f:
            f.write(text)
    if a.same_as:
        mine, theirs = json.loads(text), json.load(open(a.same_as, encoding="utf-8"))
        first = next((i for i, (x, y) in enumerate(zip(mine, theirs)) if x != y), None)
        check("answers: the same as %s (%d answers)" % (os.path.basename(a.same_as), len(mine)),
              first is None and len(mine) == len(theirs),
              "lengths %d, %d" % (len(mine), len(theirs)) if first is None else
              "answer %d:\n     %s\n     %s" % (first, json.dumps(mine[first])[:900], json.dumps(theirs[first])[:900]))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", help="a package home to use (default: a fresh copy of elm-home-difftest/0.19.3)")
    ap.add_argument("--keep", action="store_true")
    ap.add_argument("--l2r", action="store_true", help="only the L2-R review cases (projects/R)")
    ap.add_argument("--answers", help="L5: write the answers the checks saw to this JSON file")
    ap.add_argument("--same-as", help="L5: compare the answers with this file of --answers (one more check)")
    ap.add_argument("--wine", action="store_true", help="L5: BIN is fmn.exe, run by wine")
    ap.add_argument("--quick", action="store_true", help="L5: only the wine smoke test")
    a = ap.parse_args()
    exe = os.path.abspath(a.elm) if os.path.exists(a.elm) else os.path.join(W, "bin", a.elm)

    work = os.path.realpath(tempfile.mkdtemp(prefix="lsp."))
    try:
        home = a.elm_home
        if not home:
            home = os.path.join(work, "home")
            shutil.copytree(os.path.join(W, "elm-home-difftest", "0.19.3"), os.path.join(home, "0.19.3"))
        env = dict(os.environ, FIRMIANA_HOME=os.path.abspath(home))
        if a.wine:
            global WINE
            WINE = True
            env["WINEDEBUG"] = "-all"
        for name in ("ELM_HOME", "FIRMIANA_LSP_CHILD_WAIT"):
            env.pop(name, None)

        def copy(source, name):
            target = os.path.join(work, name)
            shutil.copytree(os.path.join(HERE, "projects", source), target)
            return target

        if a.quick:
            wine_quick(exe, env, copy("A", "W"))
            print("lsp: %d checks, %d failed" % (checks, failed))
            sys.exit(1 if failed else 0)
        l2r(exe, env, copy("R", "R"))
        if a.l2r:
            print("lsp: %d checks, %d failed" % (checks, failed))
            sys.exit(1 if failed else 0)
        timeouts(exe, env, copy("B", "T1"))
        cancelling(exe, env, copy("B", "T2"))
        logging(exe, env, copy("A", "T3"))
        closed(exe, env, copy("A", "T4"))
        symbol_cache(exe, env, copy("A", "T5"))
        missing(exe, env, copy("A", "T6"))
        framing(exe, env, work)
        ids(exe, env)
        recovery(exe, env, copy("A", "RC"))
        recovery_fmn(exe, env, copy("B", "RF"))
        answers(exe, env, copy("A", "A4"), "Elm", False)
        answers(exe, env, copy("B", "B4"), "mixed", True)
        large(exe, env, work)
        project(exe, env, copy("A", "A"), "Elm")
        b = copy("B", "B")
        os.rename(os.path.join(b, "elm.json"), os.path.join(b, "firmiana.json"))
        project(exe, env, b, "firmiana.json")
        mixed(exe, env, copy("B", "B2"))
        project_errors(exe, env, copy("A", "A2"))
        killed(exe, env, copy("B", "B3"))
        offline(exe, env, work, copy)
        same_as(a, work, home)
    finally:
        if a.keep:
            print("kept " + work)
        else:
            shutil.rmtree(work, ignore_errors=True)
    print("lsp: %d checks, %d failed" % (checks, failed))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
