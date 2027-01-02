#!/usr/bin/env python3
"""reactorcmds.py --new EXE --ref EXE [--elm EXE] [--work DIR] [--only same,host,port,child,make,ctrlc,elm] [--keep]
WIN-D4b3 (docs/notes/WIN-D4B.md): `reactor`, the self-hosted compiler (NEW: Kernel.Serve over t5_serve.c, each page compiled in a child
process of its own executable) against the Haskell one (REF: Snap), both on Develop.Rules.

same   the same requests to both, on copies of one project: status, body and the headers Content-Type, Location, Last-Modified,
       Accept-Ranges, Content-Range, Content-Length, byte for byte (the project's folder is ROOT in a body). Pages, .fmn, the index, static
       files, the code page, not found, assets, /sub to /sub/, If-Modified-Since and 304, ranges, HEAD, another method, and hostile paths:
       `..` and `.`, `//` at the beginning, encoded `/` and `\\`, NUL, bad UTF-8, drives, streams, device names, control characters, a dot or
       space at the end (on Linux these files are served, as Elm serves them). Also what the rules must give (status, Location).
host   Host on loopback: localhost, 127.0.0.1, [::1] with and without a port pass (WIN-FIX1: ::1 in its other forms too, LOOPBACK_FORMS),
       anything else is 421 and names the Host it got; with --host=127.0.0.1 too, with --host=0.0.0.0 there is no check; both addresses of
       localhost answer
port   a port in use (on 127.0.0.1, on ::1): exit code 1 and the text that names --port=N+1, equal; an address that is none
child  NEW only: a page whose child process is killed (SIGSEGV) is a page with status 500 and the server goes on; a file name that begins
       with `-` is a file; the hidden command with arguments that are not its own
make   the page of A.elm and of B.fmn equal to `make --output=x.html` by the same compiler, byte for byte; the index offers B.fmn as a program
ctrlc  SIGINT to the server: the exit code (killed by the signal, -2), for both (and ELM)
elm    REF against ELM (bin/elm0193: Elm's own reactor) on the requests of `same`: equal, or different only as decided (the list DECIDED)

Each server has its own copy of the project (every file with the same time) and its own package home (a copy of elm-home-difftest). Every
program runs under systemd-run (MemoryMax=10G, no swap) and timeout. The gate step fixedpoint runs this file through e1smoke.py (part
reactor). The tests do not name a binary (pkgcmds.use_programs)."""
import argparse, os, re, shutil, signal, socket, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import e1smoke
import pkgcmds

CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout"]
MTIME = 1700000000            # every file of the project: Tue, 14 Nov 2023 22:13:20 GMT
NAMED = ["content-type", "location", "last-modified", "accept-ranges", "content-range", "content-length"]

ELM_JSON = """{
    "type": "application",
    "source-directories": [
        "src"
    ],
    "elm-version": "0.19.3",
    "dependencies": {
        "direct": {
            "elm/browser": "1.0.2",
            "elm/core": "1.0.5",
            "elm/html": "1.0.1"
        },
        "indirect": {
            "elm/json": "1.1.4",
            "elm/time": "1.0.0",
            "elm/url": "1.0.0",
            "elm/virtual-dom": "1.0.6"
        }
    },
    "test-dependencies": {
        "direct": {},
        "indirect": {}
    }
}
"""

A_ELM = """module A exposing (main)

import Html exposing (text)


main =
    text "Hello from A"
"""

B_FMN = """module B exposing (main)

import Html exposing (div, text)


main =
    div [] [ text "Hello from B, a Firmiana file" ]
"""

BAD_ELM = """module Bad exposing (main)

import Html exposing (text)


main =
    text 42
"""

DASH = """module %s exposing (main)

import Html exposing (text)


main =
    text "dash"
"""


def big_module(n):
    """a module that takes a while to compile: the child test kills its compiler in the middle"""
    lines = ["module Slow exposing (main)", "", "import Html exposing (text)", ""]
    for i in range(n):
        lines += ["f%d : Int -> Int" % i, "f%d x =" % i, "    case x of", "        0 -> %d" % i, "        _ -> f%d (x - 1) + %d" % (max(i - 1, 0), i), ""]
    lines += ["main =", "    text (String.fromInt (f%d 3))" % (n - 1), ""]
    return "\n".join(lines)


# (path, bytes)
FILES = [
    ("elm.json", ELM_JSON.encode()),
    ("README.md", b"# The test project\n\nOf reactorcmds.py.\n"),
    ("src/A.elm", A_ELM.encode()),
    ("src/B.fmn", B_FMN.encode()),
    ("src/Bad.elm", BAD_ELM.encode()),
    ("src/NoMain.elm", b"module NoMain exposing (x)\n\nx = 1\n"),
    ("page.html", b"<!DOCTYPE html><html><body>static page</body></html>\n"),
    ("style.css", b"body { color: red; }\n"),
    ("data.json", b"{\"a\": [1, 2, 3]}\n"),
    ("pic.png", bytes(range(256)) * 4),
    ("notes.txt", b"0123456789abcdefghijklmnopqrstuvwxyz\n"),
    ("archive.tar.gz", b"\x1f\x8b\x08\x00not really\n"),
    ("unknown.xyz", b"<b>shown as code</b> & more\n"),
    # RELEASE-1: what a page of `make --target=wasm` loads
    ("mod.mjs", b"export const one = 1;\n"),
    ("mod.wasm", b"\x00asm\x01\x00\x00\x00"),
    ("Makefile", b"all:\n\techo hi\n"),
    ("empty.txt", b""),
    ("big.mp4", bytes((i * 7) % 251 for i in range(100000))),
    (".hidden", b"a hidden file\n"),
    ("my dir/x.txt", b"in a folder with a space\n"),
    ("sub/inner.txt", b"inner\n"),
    ("sub/deeper/d.txt", b"deeper\n"),
    ("unicod\u00e9.txt", "\u00e9t\u00e9\n".encode()),
    ("a+b.txt", b"plus\n"),
    ("a b.txt", b"space\n"),
    # names that Windows refuses or reads otherwise; on Linux they are plain files, which Elm's reactor serves
    ("back\\slash", b"a backslash in the name\n"),
    ("trail.", b"a dot at the end\n"),
    ("space ", b"a space at the end\n"),
    ("con", b"a device name on Windows\n"),
    ("nul.txt", b"a device name with an extension on Windows\n"),
    ("a:b.txt", b"a stream on Windows\n"),
    ("ctl\x01.txt", b"a control character\n"),
    ("src/-dash.elm", (DASH % "Dash").encode()),
    ("src/--help.elm", (DASH % "Help").encode()),
]

LM = "Tue, 14 Nov 2023 22:13:20 GMT"

# (name, target, extra header lines, method, what REF must give: status and optionally {header: value})
CASES = [
    ("index", "/", [], "GET", 200, {"content-type": "text/html;charset=utf-8"}),
    ("index of src", "/src/", [], "GET", 200, {}),
    ("index of a folder with a space", "/my%20dir/", [], "GET", 200, {}),
    ("index of sub/deeper", "/sub/deeper/", [], "GET", 200, {}),
    ("folder without /", "/src", [], "GET", 302, {"location": "/src/"}),
    ("folder without /, query", "/src?x=1", [], "GET", 302, {"location": "/src/"}),
    ("folder with a space without /", "/my%20dir", [], "GET", 302, {"location": "/my%20dir/"}),
    ("deeper folder without /", "/sub/deeper", [], "GET", 302, {"location": "/sub/deeper/"}),
    ("folder ./", "/./sub", [], "GET", 302, {"location": "/./sub/"}),
    ("page A.elm", "/src/A.elm", [], "GET", 200, {"content-type": "text/html"}),
    ("page B.fmn", "/src/B.fmn", [], "GET", 200, {"content-type": "text/html"}),
    ("page with errors", "/src/Bad.elm", [], "GET", 200, {"content-type": "text/html"}),
    ("page without main", "/src/NoMain.elm", [], "GET", 200, {}),
    ("page A.elm/", "/src/A.elm/", [], "GET", 200, {}),
    ("page -dash.elm", "/src/-dash.elm", [], "GET", 200, {}),
    ("page --help.elm", "/src/--help.elm", [], "GET", 200, {}),
    ("static html", "/page.html", [], "GET", 200, {"content-type": "text/html", "last-modified": LM, "accept-ranges": "bytes"}),
    ("css", "/style.css", [], "GET", 200, {"content-type": "text/css"}),
    ("json", "/data.json", [], "GET", 200, {"content-type": "application/json"}),
    ("png", "/pic.png", [], "GET", 200, {"content-type": "image/png"}),
    ("text", "/notes.txt", [], "GET", 200, {"content-type": "text/plain"}),
    ("text with a query", "/notes.txt?a=b", [], "GET", 200, {}),
    ("tar.gz (two types)", "/archive.tar.gz", [], "GET", 200, {"content-type": "application/x-tgzapplication/x-gzip"}),
    ("unknown type: code", "/unknown.xyz", [], "GET", 200, {"content-type": "text/html"}),
    ("module (.mjs)", "/mod.mjs", [], "GET", 200, {"content-type": "text/javascript"}),
    ("WebAssembly", "/mod.wasm", [], "GET", 200, {"content-type": "application/wasm"}),
    ("no extension: code", "/Makefile", [], "GET", 200, {}),
    ("empty file", "/empty.txt", [], "GET", 200, {"content-length": "0"}),
    ("hidden file", "/.hidden", [], "GET", 200, {}),
    ("file in a folder with a space", "/my%20dir/x.txt", [], "GET", 200, {}),
    ("double slash inside", "/sub//inner.txt", [], "GET", 200, {}),
    ("dot part", "/./notes.txt", [], "GET", 200, {}),
    ("unicode name", "/unicod%C3%A9.txt", [], "GET", 200, {}),
    ("plus stays a plus", "/a+b.txt", [], "GET", 200, {}),
    ("encoded plus", "/a%2Bb.txt", [], "GET", 200, {}),
    ("encoded space", "/a%20b.txt", [], "GET", 200, {}),
    ("not found", "/nope.txt", [], "GET", 404, {"content-type": "text/html;charset=utf-8"}),
    ("not found folder/", "/nope/", [], "GET", 404, {}),
    ("asset elm.js", "/_elm/elm.js", [], "GET", 200, {"content-type": "application/javascript;charset=utf-8"}),
    ("asset styles.css", "/_elm/styles.css", [], "GET", 200, {"content-type": "text/css;charset=utf-8"}),
    ("asset code font", "/_elm/source-code-pro.ttf", [], "GET", 200, {"content-type": "font/ttf;charset=utf-8"}),
    ("asset sans font", "/_elm/source-sans-pro.ttf", [], "GET", 200, {}),
    ("asset favicon", "/favicon.ico", [], "GET", 200, {"content-type": "image/x-icon;charset=utf-8"}),
    ("no waiting.gif", "/_elm/waiting.gif", [], "GET", 404, {}),
    ("asset with ./", "/./_elm/elm.js", [], "GET", 404, {}),
    # If-Modified-Since
    ("304: same time", "/notes.txt", ["If-Modified-Since: " + LM], "GET", 304, {}),
    ("304: later", "/notes.txt", ["If-Modified-Since: Wed, 15 Nov 2023 00:00:00 GMT"], "GET", 304, {}),
    ("304: full names, lower case", "/notes.txt", ["If-Modified-Since: tuesday, 14 november 2023 22:13:20 GMT"], "GET", 304, {}),
    ("200: gmt in lower case", "/notes.txt", ["If-Modified-Since: Tue, 14 Nov 2023 22:13:20 gmt"], "GET", 200, {}),
    ("304: day in one digit, spaces", "/notes.txt", ["If-Modified-Since: Wed,  1 May 2024  00:00:00 GMT"], "GET", 304, {}),
    ("200: one second earlier", "/notes.txt", ["If-Modified-Since: Tue, 14 Nov 2023 22:13:19 GMT"], "GET", 200, {}),
    ("200: nonsense date", "/notes.txt", ["If-Modified-Since: yesterday"], "GET", 200, {}),
    ("pages ignore If-Modified-Since", "/src/A.elm", ["If-Modified-Since: " + LM], "GET", 200, {}),
    # Range
    ("range 0-9", "/big.mp4", ["Range: bytes=0-9"], "GET", 206, {"content-range": "bytes 0-9/100000", "content-length": "10"}),
    ("range from", "/big.mp4", ["Range: bytes=99990-"], "GET", 206, {"content-range": "bytes 99990-99999/100000"}),
    ("range suffix", "/big.mp4", ["Range: bytes=-5"], "GET", 206, {"content-range": "bytes 99995-99999/100000"}),
    ("range 0-0", "/notes.txt", ["Range: bytes=0-0"], "GET", 206, {}),
    ("range past the end", "/big.mp4", ["Range: bytes=200000-"], "GET", 416, {"content-range": "bytes */100000"}),
    ("range end cut", "/big.mp4", ["Range: bytes=99000-200000"], "GET", 206, {"content-range": "bytes 99000-99999/100000"}),
    ("range reversed", "/big.mp4", ["Range: bytes=9-2"], "GET", 200, {}),
    ("two ranges", "/big.mp4", ["Range: bytes=0-1,5-6"], "GET", 200, {}),
    ("range other unit", "/big.mp4", ["Range: lines=0-1"], "GET", 200, {}),
    ("range of an empty file", "/empty.txt", ["Range: bytes=0-"], "GET", 416, {}),
    ("range of code", "/unknown.xyz", ["Range: bytes=0-3"], "GET", 200, {}),
    # methods
    ("HEAD of a file", "/notes.txt", [], "HEAD", 200, {}),
    ("HEAD of a page", "/src/A.elm", [], "HEAD", 200, {}),
    ("POST", "/notes.txt", ["Content-Length: 0"], "POST", 405, {}),
    ("Host of another site", "/notes.txt", ["Host: evil.example"], "GET", 421, {}),
    # hostile paths
    ("dot dot", "/src/../notes.txt", [], "GET", 404, {}),
    ("dot dot at the start", "/../etc/passwd", [], "GET", 404, {}),
    ("dot dot to a file beside the project", "/../secret.txt", [], "GET", 404, {}),
    ("encoded dot dot beside", "/%2E%2E/secret.txt", [], "GET", 404, {}),
    ("dot dot and encoded slash beside", "/..%2Fsecret.txt", [], "GET", 404, {}),
    ("dot dot inside, beside", "/src/../../secret.txt", [], "GET", 404, {}),
    ("dot dot folder beside", "/../", [], "GET", 404, {}),
    ("encoded dot dot", "/%2E%2E/%2E%2E/etc/passwd", [], "GET", 404, {}),
    ("encoded slashes and dot dot", "/..%2F..%2Fetc%2Fpasswd", [], "GET", 404, {}),
    ("dot dot folder", "/sub/..", [], "GET", 404, {}),
    ("double slash at the start", "//etc/passwd", [], "GET", 404, {}),
    ("double slash folder", "//sub", [], "GET", 404, {}),
    ("triple slash", "///sub/", [], "GET", 404, {}),
    ("encoded slash at the start", "/%2Fetc/passwd", [], "GET", 404, {}),
    ("encoded backslash name", "/back%5Cslash", [], "GET", 200, {}),
    ("backslash dot dot", "/..%5Cnotes.txt", [], "GET", 404, {}),
    ("NUL", "/notes.txt%00.png", [], "GET", 400, {}),
    ("bad UTF-8", "/%FF%FE", [], "GET", 400, {}),
    ("bad percent", "/%zz", [], "GET", 400, {}),
    ("drive", "/C:/Windows/win.ini", [], "GET", 404, {}),
    ("stream name", "/a:b.txt", [], "GET", 200, {}),
    ("device name", "/con", [], "GET", 200, {}),
    ("device name with an extension", "/nul.txt", [], "GET", 200, {}),
    ("dot at the end", "/trail.", [], "GET", 200, {}),
    ("dot at the end of a missing file", "/notes.txt.", [], "GET", 404, {}),
    ("space at the end", "/space%20", [], "GET", 200, {}),
    ("control character", "/ctl%01.txt", [], "GET", 200, {}),
    ("line feed", "/notes.txt%0A", [], "GET", 404, {}),
    ("absolute path", "/%2Fetc%2Fpasswd", [], "GET", 404, {}),
    ("home", "/~/.bashrc", [], "GET", 404, {}),
]

# REF against Elm's own reactor (ELM): what differs by decision (docs/notes/WIN-D4B.md). Anything else must be equal.
DECIDED = {
    "folder without /, query": "the query is not kept in Location (Kernel.Serve has none)",
    "page B.fmn": ".fmn files are programs",
    "module (.mjs)": "served as a script (Elm shows it as code)",
    "WebAssembly": "served as application/wasm (Elm shows it as code)",
    "range end cut": "RFC 9110: an end past the file is cut (Snap: 416)",
    "range reversed": "RFC 9110: an invalid range is ignored (Snap: 416)",
    "POST": "405 for methods other than GET and HEAD (as t5_serve.c; Elm compiles or serves)",
    "plus stays a plus": "`+` in a path is a plus (Snap decodes it as a space)",
    "Host of another site": "421 on loopback, against DNS rebinding (Elm listens on 0.0.0.0 and has no check)",
    "NUL": "400 (as t5_serve.c; Snap: 404)",
    "bad UTF-8": "400 (as t5_serve.c)",
    "bad percent": "400 (as t5_serve.c)",
}


def env_for(home):
    """e1smoke's, and no package site: a make must not ask the real one for news (Registry.update)"""
    return dict(e1smoke.env_for(home), https_proxy="http://127.0.0.1:9", http_proxy="http://127.0.0.1:9")


def log(*a):
    print(*a, flush=True)


def free_port():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close()
    return p


def write_project(d):
    shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    for path, data in FILES:
        f = os.path.join(d, path)
        os.makedirs(os.path.dirname(f), exist_ok=True)
        open(f, "wb").write(data)
    for p, dirs, fs in os.walk(d):
        for f in fs: os.utime(os.path.join(p, f), (MTIME, MTIME))
    return d


class Server:
    """`reactor` with these arguments in a copy of the project"""

    def __init__(self, exe, work, name, args, prints_ready=True, project=True):
        self.dir = write_project(os.path.join(work, name)) if project else os.path.join(work, name)
        self.home = e1smoke.fresh_home(os.path.join(work, "home-" + name)) if not os.path.isdir(os.path.join(work, "home-" + name)) else os.path.join(work, "home-" + name)
        self.port = free_port()
        self.out = open(os.path.join(work, name + ".out"), "wb")
        self.err = open(os.path.join(work, name + ".err"), "wb")
        args = [a.replace("PORT", str(self.port)) for a in args]
        self.p = subprocess.Popen(CAP + ["600", exe, "reactor"] + args, cwd=self.dir, env=env_for(self.home), stdout=self.out, stderr=self.err)
        self.outname = os.path.join(work, name + ".out")
        deadline = time.time() + 120
        while time.time() < deadline and self.p.poll() is None:
            if (not prints_ready or b"Go to " in open(self.outname, "rb").read()) and self.connects():
                break
            time.sleep(0.05)

    def connects(self, host="127.0.0.1"):
        try:
            s = socket.create_connection((host, self.port), timeout=2); s.close(); return True
        except OSError:
            return False

    def server_pid(self):
        """the compiler itself: below systemd-run's scope and timeout"""
        for pid in children(self.p.pid):
            for c in [pid] + children(pid):
                if cmdline(c)[:1] and os.path.basename(cmdline(c)[0]) not in ("timeout", "systemd-run"): return c
        return None

    def stop(self):
        if self.p.poll() is None:
            self.p.terminate()
            try: self.p.wait(10)
            except subprocess.TimeoutExpired: self.p.kill(); self.p.wait()
        self.out.close(); self.err.close()


def children(pid):
    try: return [int(x) for x in open("/proc/%d/task/%d/children" % (pid, pid)).read().split()]
    except OSError: return []


def cmdline(pid):
    try: return [x.decode(errors="replace") for x in open("/proc/%d/cmdline" % pid, "rb").read().split(b"\0") if x]
    except OSError: return []


# WIN-FIX1: the other forms of ::1 (Develop.LoopbackHost; Windows PowerShell's Invoke-WebRequest got 421 for http://[::1]:P/ on a real
# Windows 11), and Hosts near them that are not loopback
LOOPBACK_FORMS = (("[0:0:0:0:0:0:0:1]:PORT", 200), ("[0000:0000:0000:0000:0000:0000:0000:0001]:PORT", 200), ("[0::1]:PORT", 200), ("[::0001]", 200),
                  ("[::0.0.0.1]:PORT", 200), ("[::1%251]:PORT", 200), ("[::1%1]", 200), ("[::1%25eth0]:PORT", 200), ("[0:0:0:0:0:0:0:1%0]:PORT", 200),
                  ("[::ffff:127.0.0.1]:PORT", 421), ("[::]:PORT", 421), ("[::1]:", 421), ("[::1]x", 421), ("[::1", 421), ("[::1]:PORT:1", 421),
                  ("[::1%]:PORT", 421), ("[::1:1]:PORT", 421), ("::1", 421), ("[localhost]:PORT", 421), ("[127.0.0.1]:PORT", 421))


def request(port, target, extra=(), method="GET", host="localhost:PORT", address="127.0.0.1", version="HTTP/1.1", timeout=300):
    """(status, {header: value}, body) of one request on its own connection; (0, {}, error) when there is no answer"""
    lines = ["%s %s %s" % (method, target, version)]
    if any(e.lower().startswith("host:") for e in extra): host = None
    if host is not None: lines.append("Host: " + host.replace("PORT", str(port)))
    lines += list(extra) + ["Connection: close", "", ""]
    try:
        s = socket.create_connection((address, port), timeout=timeout)
        s.sendall("\r\n".join(lines).encode("latin-1"))
        data = b""
        while True:
            chunk = s.recv(65536)
            if not chunk: break
            data += chunk
        s.close()
    except OSError as e:
        return 0, {}, str(e).encode()
    head, _, body = data.partition(b"\r\n\r\n")
    hl = head.decode("latin-1").split("\r\n")
    m = re.match(r"HTTP/1\.\d (\d+)", hl[0] if hl else "")
    if not m: return 0, {}, data[:200]
    headers = {}
    for l in hl[1:]:
        k, _, v = l.partition(":")
        headers[k.strip().lower()] = v.strip()
    if headers.get("transfer-encoding", "").lower() == "chunked": body = unchunk(body)
    return int(m.group(1)), headers, body


def unchunk(b):
    out = b""
    while b:
        size, _, rest = b.partition(b"\r\n")
        n = int(size.split(b";")[0] or b"0", 16)
        if n == 0: break
        out += rest[:n]; b = rest[n + 2:]
    return out


def view(server, answer, method="GET"):
    """what is compared: the status, the named headers, the body with the project's folder as ROOT. Not Content-Length for HEAD: Snap leaves
    it out there, t5_serve.c gives it (as for GET)"""
    status, headers, body = answer
    return status, {k: headers[k] for k in NAMED if k in headers and not (k == "content-length" and (status == 304 or method == "HEAD"))}, body.replace(server.dir.encode(), b"ROOT")


def diff_text(a, b):
    if a[0] != b[0]: return "status %s / %s" % (a[0], b[0])
    if a[1] != b[1]: return "headers %s / %s" % (a[1], b[1])
    i = next((i for i in range(min(len(a[2]), len(b[2]))) if a[2][i] != b[2][i]), min(len(a[2]), len(b[2])))
    return "body (%d / %d bytes) from byte %d: %r / %r" % (len(a[2]), len(b[2]), i, a[2][max(0, i - 40):i + 60], b[2][max(0, i - 40):i + 60])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--new", required=True); ap.add_argument("--ref", required=True); ap.add_argument("--elm")
    ap.add_argument("--work", default=os.path.join(os.environ.get("TMPDIR", "/tmp"), "reactorcmds"))
    ap.add_argument("--only", default="same,host,port,child,make,ctrlc,elm")
    ap.add_argument("--keep", action="store_true")
    a = ap.parse_args()
    new, ref = os.path.abspath(a.new), os.path.abspath(a.ref)
    elm = os.path.abspath(a.elm) if a.elm else None
    pkgcmds.use_programs(new, ref, *([elm] if elm else []))
    work = os.path.abspath(a.work); shutil.rmtree(work, ignore_errors=True); os.makedirs(work)
    open(os.path.join(work, "secret.txt"), "w").write("beside the project: never served\n")
    only = a.only.split(",")
    bad = [0]; count = [0]

    def say(ok, text):
        count[0] += 1; bad[0] += not ok
        log(("ok   " if ok else "FAIL ") + text)
        return ok

    def expect(name, got, status, want):
        problems = []
        if got[0] != status: problems.append("status %s, not %s" % (got[0], status))
        for k, v in want.items():
            if got[1].get(k) != v: problems.append("%s %r, not %r" % (k, got[1].get(k), v))
        return problems

    servers = []
    try:
        if "same" in only or "elm" in only:
            s_new = Server(new, work, "new", ["--port=PORT"]); s_ref = Server(ref, work, "ref", ["--port=PORT"]); servers += [s_new, s_ref]
            say(s_new.p.poll() is None and s_ref.p.poll() is None, "both servers listen")
            answers = {}
            for name, target, extra, method, status, want in CASES:
                answers[name] = {k: view(s, request(s.port, target, extra, method), method) for k, s in (("new", s_new), ("ref", s_ref))}
            if "same" in only:
                for name, target, extra, method, status, want in CASES:
                    n, r = answers[name]["new"], answers[name]["ref"]
                    problems = expect(name, r, status, want)
                    say(n == r and not problems, "same: %s (%s %s): %s" % (name, method, target, "equal, %d" % r[0] if n == r else diff_text(n, r))
                        + ("" if not problems else "; REF: " + ", ".join(problems)))
                # the assets of NEW (C arrays) are the Haskell compiler's
            if "elm" in only and elm:
                s_elm = Server(elm, work, "elm", ["--port=PORT"]); servers.append(s_elm)
                say(s_elm.p.poll() is None, "elm: Elm's reactor listens")
                for name, target, extra, method, status, want in CASES:
                    e = view(s_elm, request(s_elm.port, target, extra, method), method)
                    r = answers[name]["ref"]
                    # Elm's reactor sends most bodies chunked, without Content-Length
                    e, r = [(x[0], {h: v for h, v in x[1].items() if h != "content-length"}, x[2]) for x in (e, r)]
                    compiled = (name.startswith("page") and name != "page B.fmn") or name == "asset elm.js" or name.startswith("index") or name == "HEAD of a page" or name == "pages ignore If-Modified-Since"
                    # compiled JavaScript (pages, elm.js, the index's front end) is Firmiana's, not Elm's: there status and headers only
                    rr, ee = (r[0], r[1], b"") if compiled else r, (e[0], e[1], b"") if compiled else e
                    if name in DECIDED:
                        say(rr != ee, "elm: %s: differs as decided (%s): %s" % (name, DECIDED[name], diff_text(rr, ee) if rr != ee else "EQUAL"))
                    else:
                        say(rr == ee, "elm: %s (%s): %s" % (name, target, "equal, %d" % r[0] if rr == ee else diff_text(rr, ee)))
                s_elm.stop()
            for s in (s_new, s_ref): s.stop()

        if "host" in only:
            for k, exe in (("new", new), ("ref", ref)):
                s = Server(exe, work, "host-" + k, ["--port=PORT"], project=False) if os.path.isdir(os.path.join(work, "host-" + k)) else Server(exe, work, "host-" + k, ["--port=PORT"])
                servers.append(s)
                for host, status in (("localhost:PORT", 200), ("localhost", 200), ("127.0.0.1:PORT", 200), ("127.0.0.1", 200), ("[::1]:PORT", 200), ("[::1]", 200),
                                     ("LOCALHOST:PORT", 200), ("evil.example:PORT", 421), ("localhost.evil.example", 421), ("localhost:abc", 421), ("localhost:", 421),
                                     ("127.0.0.2", 421), ("[::2]", 421), ("0.0.0.0", 421), ("", 421)) + LOOPBACK_FORMS:
                    got = request(s.port, "/notes.txt", host=host)
                    say(got[0] == status, "host, %s: Host %r gives %d (%s)" % (k, host, status, got[0]))
                    if status == 421:
                        named = b"The request named: " + host.replace("PORT", str(s.port)).encode() + b"\n"
                        say(got[2].endswith(named), "host, %s: the 421 for Host %r names it (%r)" % (k, host, got[2][-80:]))
                got = request(s.port, "/notes.txt", host=None, version="HTTP/1.0")
                say(got[0] == 200, "host, %s: HTTP/1.0 without Host gives 200 (%s)" % (k, got[0]))
                got = request(s.port, "/notes.txt", host=None)
                say(got[0] == 400, "host, %s: HTTP/1.1 without Host gives 400 (%s)" % (k, got[0]))
                v6 = request(s.port, "/notes.txt", address="::1")
                say(v6[0] == 200, "host, %s: localhost answers on ::1 too (%s)" % (k, v6[0]))
                s.stop()
                s = Server(exe, work, "host127-" + k, ["--port=PORT", "--host=127.0.0.1"]); servers.append(s)
                got = request(s.port, "/notes.txt", host="evil.example"); say(got[0] == 421, "host, %s: --host=127.0.0.1 checks Host too (%s)" % (k, got[0]))
                say(not s.connects("::1"), "host, %s: --host=127.0.0.1 does not listen on ::1" % k)
                text = open(s.outname, errors="replace").read()
                say("Go to http://127.0.0.1:%d " % s.port in text, "host, %s: the address in the line it prints (%r)" % (k, text.strip()))
                s.stop()
                s = Server(exe, work, "hostall-" + k, ["--port=PORT", "--host=0.0.0.0"]); servers.append(s)
                got = request(s.port, "/notes.txt", host="evil.example"); say(got[0] == 200, "host, %s: --host=0.0.0.0 has no check (%s)" % (k, got[0]))
                s.stop()

        if "port" in only:
            texts = {}
            for where in ("127.0.0.1", "::1"):
                blocker = socket.socket(socket.AF_INET6 if ":" in where else socket.AF_INET)
                blocker.bind((where, 0)); blocker.listen(1); port = blocker.getsockname()[1]
                for k, exe in (("new", new), ("ref", ref)):
                    home = e1smoke.fresh_home(os.path.join(work, "home-port")) if not os.path.isdir(os.path.join(work, "home-port")) else os.path.join(work, "home-port")
                    p = subprocess.run(CAP + ["60", exe, "reactor", "--port=%d" % port], cwd=work, env=env_for(home), capture_output=True, text=True, errors="replace")
                    texts[(where, k)] = (p.returncode, p.stdout, p.stderr)
                    say(p.returncode == 1 and "--port=%d" % (port + 1) in p.stderr, "port, %s: in use on %s: exit %d, names --port=%d" % (k, where, p.returncode, port + 1))
                blocker.close()
                say(texts[(where, "new")] == texts[(where, "ref")], "port: in use on %s: the same exit code and text (%r)" % (where, texts[(where, "ref")][2].strip()[:160]))
            for host in ("example.com", "1.2.3", "[::1]", "local host"):
                got = {}
                for k, exe in (("new", new), ("ref", ref)):
                    p = subprocess.run(CAP + ["60", exe, "reactor", "--host=" + host], cwd=work, env=env_for(os.path.join(work, "home-port")), capture_output=True, text=True, errors="replace")
                    got[k] = (p.returncode, p.stdout, p.stderr)
                say(got["new"] == got["ref"] and got["ref"][0] == 1, "port: --host=%s refused, the same text (exit %d)" % (host, got["ref"][0]))

        if "child" in only:
            s = Server(new, work, "child", ["--port=PORT"]); servers.append(s)
            open(os.path.join(s.dir, "src", "Slow.elm"), "w").write(big_module(1500))
            import threading
            result = {}
            t = threading.Thread(target=lambda: result.update(answer=request(s.port, "/src/Slow.elm")))
            t.start()
            killed = None; deadline = time.time() + 120
            while time.time() < deadline and killed is None and t.is_alive():
                for pid in all_pids():
                    c = cmdline(pid)
                    if len(c) >= 3 and c[1] == "__reactor-page" and c[2] == "src/Slow.elm":
                        time.sleep(0.2); os.kill(pid, signal.SIGSEGV); killed = pid; break
                time.sleep(0.01)
            t.join(300)
            got = result.get("answer", (0, {}, b""))
            say(killed is not None and got[0] == 500 and b"exit code" in got[2], "child: a killed child gives 500 and a page (%s, %r)" % (got[0], got[2][-200:]))
            after = request(s.port, "/src/A.elm")
            say(after[0] == 200 and s.p.poll() is None, "child: the server goes on (%s)" % after[0])
            left = [pid for pid in all_pids() if "__reactor-page" in cmdline(pid)[1:2]]
            say(not left, "child: no child process is left (%s)" % left)
            say(not [f for f in os.listdir(os.environ.get("TMPDIR", "/tmp")) if f.startswith("reactor-page") and os.path.getmtime(os.path.join(os.environ.get("TMPDIR", "/tmp"), f)) > time.time() - 600],
                "child: no page file is left in TMPDIR")
            s.stop()
            for args, why in ((["__reactor-page"], "no arguments"), (["__reactor-page", "a", "b", "c"], "three arguments")):
                p = subprocess.run(CAP + ["60", new] + args, cwd=work, env=env_for(os.path.join(work, "home-child")), capture_output=True, text=True, errors="replace")
                say(p.returncode == 2 and "__reactor-page" in p.stderr, "child: the hidden command with %s: exit %d" % (why, p.returncode))

        if "make" in only:
            for k, exe in (("new", new), ("ref", ref)):
                s = Server(exe, work, "make-" + k, ["--port=PORT"]); servers.append(s)
                for src in ("src/A.elm", "src/B.fmn"):
                    page = request(s.port, "/" + src)
                    out = os.path.join(s.dir, "made.html")
                    p = subprocess.run(CAP + ["300", exe, "make", src, "--output=" + out], cwd=s.dir, env=env_for(s.home), capture_output=True, text=True, errors="replace")
                    same = p.returncode == 0 and os.path.exists(out) and open(out, "rb").read() == page[2] and b"Hello from" in page[2]
                    say(same and page[0] == 200, "make, %s: the page of %s equals make --output=x.html (%d bytes)" % (k, src, len(page[2])))
                errors = request(s.port, "/src/Bad.elm")
                say(errors[0] == 200 and b"Elm.Errors.init" in errors[2] and b"TYPE MISMATCH" in errors[2], "make, %s: the page of Bad.elm is the page of its errors, status 200" % k)
                index = request(s.port, "/src/")
                flat = re.sub(rb"\s+", b"", index[2])
                say(b'{"name":"B.fmn","runnable":true}' in flat and b'{"name":"A.elm","runnable":true}' in flat and b'{"name":"NoMain.elm","runnable":false}' in flat,
                    "make, %s: the index offers B.fmn as a program" % k)
                s.stop()

        if "ctrlc" in only:
            for k, exe in [("new", new), ("ref", ref)] + ([("elm", elm)] if elm else []):
                s = Server(exe, work, "ctrlc-" + k, ["--port=PORT"]); servers.append(s)
                pid = s.server_pid()
                if pid: os.kill(pid, signal.SIGINT)
                try: rc = s.p.wait(30)
                except subprocess.TimeoutExpired: rc = "still running"
                say(rc == -2, "ctrlc, %s: SIGINT ends it, killed by the signal (%s)" % (k, rc))
                s.stop()
    finally:
        for s in servers: s.stop()

    log("reactorcmds: %d checks, %d failed" % (count[0], bad[0]))
    if not a.keep and not bad[0]: shutil.rmtree(work, ignore_errors=True)
    return 1 if bad[0] else 0


def all_pids():
    return [int(x) for x in os.listdir("/proc") if x.isdigit()]


if __name__ == "__main__":
    sys.exit(main())
