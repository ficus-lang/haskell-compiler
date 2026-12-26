#!/usr/bin/env python3
"""serve.py --compiler FIRMIANA [--work DIR] [--only linux,wine] [--mingw CLANG] [--keep]
WIN-D4b2: the HTTP server of `reactor` (firmiana-tools/t5/kernel: t5_serve.c, Kernel/Serve.fmn; docs/notes/WIN-D4B.md), the gate step `t5serve`.

serve/ServeMain.fmn is compiled to C once. linux: gcc with ASan and UBSan. wine: llvm-mingw, no sanitizer, run under Wine. Both get the
same requests from this program, over sockets on loopback and free ports only: hostile ones (cut at every byte, too long, without an end, changed at random),
many and slow clients, clients that go away, ranges, files, addresses. The time limits are shorter than in the product (LIMITS).
The last line is `t5serve: linux N checks, wine N checks, M failed`; SKIP in place of a count without Wine or llvm-mingw."""
import argparse, os, random, re, shutil, signal, socket, struct, subprocess, sys, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
KERNEL = os.path.join(ROOT, "firmiana-tools", "t5", "kernel")
sys.path.insert(0, os.path.join(ROOT, "firmiana-tools", "t5", "check"))
import kernels

CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "600"]
HEAD, WRITE, PARTING, EVICT = 2.0, 2.0, 0.5, 0.4
LIMITS = ["-DT5_SERVE_%s_MS=%d" % (n, s * 1000) for n, s in (("HEAD", HEAD), ("WRITE", WRITE), ("LINGER", PARTING), ("EVICT", EVICT))]
HOST = b"Host: localhost\r\n"
BIG = bytes(i * 7 % 251 for i in range(100003))


def build(a, work):
    home = kernels.home(work)
    d = kernels.project(os.path.join(work, "project"), [os.path.join(HERE, "serve")])
    env = dict(os.environ, ELM_HOME=home); env.pop("FIRMIANA_HOME", None)
    log = open(os.path.join(work, "build.log"), "w")
    def run(*cmd): return subprocess.run(CAP + list(cmd), cwd=d, env=env, stdout=log, stderr=log).returncode == 0
    common = ["-w", "-ffp-contract=off", "-ffunction-sections", "-Wl,--gc-sections", "-I" + os.path.join(ROOT, "runtime")] + LIMITS
    if not run(os.path.abspath(a.compiler), "make", "src/ServeMain.fmn", "--output=main.c"): return None
    made = {}
    if "linux" in a.only:
        made["linux"] = run("gcc", "-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", *common, "main.c", *kernels.sources(), "-o", "main", "-lm", "-lpthread", "-lz") and [os.path.join(d, "main")]
    if "wine" in a.only and os.path.isfile(a.mingw) and shutil.which("wine"):
        made["wine"] = run(a.mingw, "-O1", *common, "main.c", *[os.path.join(KERNEL, "t5_%s.c" % n) for n in ("io", "serve", "text", "win_fs", "win_proc")],
                           "-o", "main.exe", "-static", "-lm", "-lwinpthread", "-lws2_32", "-lshell32", "-lole32", "-luuid") and ["wine", os.path.join(d, "main.exe")]
    return made


class Server:
    def __init__(self, cmd, d, env, address="localhost", port=0, extra=()):
        self.err = open(os.path.join(d, "..", "stderr.txt"), "ab+"); self.err.seek(0, 2); self.mark = self.err.tell()
        self.p = subprocess.Popen(CAP + cmd + [address, str(port)] + list(extra), cwd=d, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=self.err)
        line = self.p.stdout.readline().decode(errors="replace").strip()
        self.port = int(line[5:]) if line.startswith("port ") else None
        if self.port is None: self.p.wait()

    def said(self):
        self.err.seek(self.mark); return self.err.read().decode(errors="replace")

    def connect(self, host="127.0.0.1", timeout=20, buffer=None):
        s = socket.socket(socket.AF_INET6 if ":" in host else socket.AF_INET)
        if buffer: s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, buffer)
        s.settimeout(timeout); s.connect((host, self.port)); s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        return s

    def ask(self, data, **kw):
        with self.connect(**kw) as s: s.sendall(data); return rest(s)

    def get(self, path, *headers, method=b"GET", **kw):
        return parse(self.ask(method + b" " + path + b" HTTP/1.1\r\n" + HOST + b"".join(h + b"\r\n" for h in headers) + b"\r\n", **kw))

    def stop(self):
        """(how it ended, what it said last)"""
        try: self.get(b"/stop")
        except OSError: pass
        return self.end()

    def end(self):
        try: out = self.p.communicate(timeout=30)[0].decode(errors="replace")
        except subprocess.TimeoutExpired: self.p.kill(); out = "TIMEOUT"
        return self.p.returncode, out.strip()


def rest(s):
    """until the server closes; a reset is an error"""
    got = []
    while True:
        b = s.recv(1 << 16)
        if not b: return b"".join(got)
        got.append(b)


def parse(raw):
    """(status, headers, body) of exactly one well-formed answer; (0, {}, raw) otherwise"""
    head, sep, body = raw.partition(b"\r\n\r\n")
    lines = head.split(b"\r\n"); m = re.fullmatch(rb"HTTP/1\.1 (\d\d\d) [A-Za-z ]+", lines[0])
    if not (sep and m): return 0, {}, raw
    h = {}
    for l in lines[1:]:
        k, c, v = l.partition(b": ")
        if not c or k.lower() in h: return 0, {}, raw
        h[k.lower().decode()] = v.decode("latin1")
    if h.get("connection") != "close" or not re.fullmatch(r"(Sun|Mon|Tue|Wed|Thu|Fri|Sat), \d\d [A-Z][a-z][a-z] \d{4} \d\d:\d\d:\d\d GMT", h.get("date", "")): return 0, {}, raw
    return int(m.group(1)), h, body


def full(r):
    return r[0] if r[0] in (204, 304) or r[1].get("content-length") == str(len(r[2])) else -r[0]


def reset(s):
    s.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0)); s.close()


# what is not HTTP as the server wants it: (name, bytes, the status)
G = b"GET / HTTP/1.1\r\n"
BAD = [
    ("an empty line first", b"\r\n" + G + HOST + b"\r\n", 400), ("HTTP/0.9", b"GET /\r\n\r\n", 400), ("no method", b" / HTTP/1.1\r\n" + HOST + b"\r\n", 400),
    ("two spaces", b"GET  / HTTP/1.1\r\n" + HOST + b"\r\n", 400), ("a space at the end", b"GET / HTTP/1.1 \r\n" + HOST + b"\r\n", 400), ("a space in the path", b"GET /a b HTTP/1.1\r\n" + HOST + b"\r\n", 400),
    ("a tab", b"GET\t/\tHTTP/1.1\r\n" + HOST + b"\r\n", 400), ("HTTP/2.0", b"GET / HTTP/2.0\r\n" + HOST + b"\r\n", 505), ("the start of HTTP/2", b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n", 505),
    ("HTTP/1.", b"GET / HTTP/1.\r\n" + HOST + b"\r\n", 400), ("HTTP/1.10", b"GET / HTTP/1.10\r\n" + HOST + b"\r\n", 400), ("http/1.1", b"GET / http/1.1\r\n" + HOST + b"\r\n", 400), ("ICY", b"GET / ICY/1.1\r\n" + HOST + b"\r\n", 400),
    ("a whole address", b"GET http://localhost/ HTTP/1.1\r\n" + HOST + b"\r\n", 400), ("no slash", b"GET a HTTP/1.1\r\n" + HOST + b"\r\n", 400), ("a star", b"GET * HTTP/1.1\r\n" + HOST + b"\r\n", 400), ("#", b"GET /a#b HTTP/1.1\r\n" + HOST + b"\r\n", 400),
    ("TLS", b"\x16\x03\x01\x02\x00\x01\x00\x01\xfc\x03\x03", 400), ("NUL in the path", b"GET /a\x00b HTTP/1.1\r\n", 400), ("NUL in a header", G + b"X: \x00", 400), ("NUL alone", b"\x00", 400),
    ("%00", b"GET /a%00b HTTP/1.1\r\n" + HOST + b"\r\n", 400), ("%", b"GET /% HTTP/1.1\r\n" + HOST + b"\r\n", 400), ("%4", b"GET /%4 HTTP/1.1\r\n" + HOST + b"\r\n", 400), ("%zz", b"GET /%zz HTTP/1.1\r\n" + HOST + b"\r\n", 400), ("%4?", b"GET /%4?1 HTTP/1.1\r\n" + HOST + b"\r\n", 400),
    ("%-1", b"GET /%-1 HTTP/1.1\r\n" + HOST + b"\r\n", 400), ("%ff", b"GET /%ff HTTP/1.1\r\n" + HOST + b"\r\n", 400), ("%c0%ae", b"GET /%c0%ae%c0%ae/ HTTP/1.1\r\n" + HOST + b"\r\n", 400), ("a surrogate", b"GET /%ed%a0%80 HTTP/1.1\r\n" + HOST + b"\r\n", 400),
    ("half a letter", b"GET /\xc3 HTTP/1.1\r\n" + HOST + b"\r\n", 400), ("a control character", b"GET /\x01 HTTP/1.1\r\n" + HOST + b"\r\n", 400), ("DEL", b"GET /\x7f HTTP/1.1\r\n" + HOST + b"\r\n", 400),
    ("line feeds alone", b"GET / HTTP/1.1\nHost: x\n\n", 400), ("one line feed alone", G + b"Host: x\nX: y\r\n\r\n", 400), ("a carriage return alone", G + b"Host: x\rX: y\r\n\r\n", 400),
    ("no Host", G + b"\r\n", 400), ("two Hosts", G + HOST + HOST + b"\r\n", 400), ("two Ranges", G + HOST + b"Range: bytes=0-1\r\nrange: bytes=2-3\r\n\r\n", 400), ("a Host that is not ASCII", G + b"Host: \xc3\xa9\r\n\r\n", 400),
    ("a line without a colon", G + HOST + b"abc\r\n\r\n", 400), ("no name", G + HOST + b": x\r\n\r\n", 400), ("a space before the colon", G + b"Host : x\r\n\r\n", 400), ("a continued line", G + HOST + b" more\r\n\r\n", 400), ("a control character in a header", G + HOST + b"X: \x01\r\n\r\n", 400),
    ("POST", b"POST / HTTP/1.1\r\n" + HOST + b"Content-Length: 3\r\n\r\nabc", 405), ("OPTIONS *", b"OPTIONS * HTTP/1.1\r\n" + HOST + b"\r\n", 405), ("CONNECT", b"CONNECT a:1 HTTP/1.1\r\n" + HOST + b"\r\n", 405), ("get", b"get / HTTP/1.1\r\n" + HOST + b"\r\n", 405), ("GETS", b"GETS / HTTP/1.1\r\n" + HOST + b"\r\n", 405),
    ("HEAD, then nonsense", b"HEAD / HTTP/1.1\r\nabc\r\n\r\n", 400),
]
# target, the path that Firmiana gets
PATHS = [(b"/", "/"), (b"/a/b.elm", "/a/b.elm"), (b"/a?b=%zz&c", "/a"), (b"/?", "/"), (b"/a+b", "/a+b"), (b"/%41%6a%6A", "/Ajj"), (b"/%2541", "/%41"), (b"/%2F%2f", "///"), (b"/%3F?x", "/?"), (b"/%23", "/#"), (b"/a%20b", "/a b"), (b"/a%0Ab", "/a\nb"),
         (b"/%C3%A9", "/é"), (b"/\xc3\xa9", "/é"), (b"/%F0%9F%98%80", "/😀"), (b"/../%2e%2e/..%5c", "/../../..\\"), (b"//a//", "//a//"), (b"/C:%5Cx", "/C:\\x"), (b"/.hidden", "/.hidden"), (b"/%7F", "/\x7f")]
RANGES = [b"bytes=0-0", b"bytes=0-", b"bytes=5-9", b"bytes=100002-", b"bytes=100003-", b"bytes=100002-100002", b"bytes=99999-200000", b"bytes=-1", b"bytes=-5", b"bytes=-100003", b"bytes=-999999", b"bytes=-0", b"BYTES=1-2",
          b"bytes=9-5", b"bytes=-", b"bytes=", b"bytes", b"", b"bytes=a-b", b"bytes=1-b", b"bytes=0-1,5-6", b"bytes=--5", b"bytes=+1-2", b"bytes= 1-2", b"bytes=1-2-3", b"lines=0-1", b"bytes=99999999999999999999999-", b"bytes=0-99999999999999999999999", b"bytes=-99999999999999999999999",
          b"bytes=18446744073709551616-18446744073709551617"]


def wanted(r):
    """the reference: (status, the part) for a Range of big.bin"""
    size = len(BIG); m = re.fullmatch(rb"bytes=(\d*)-(\d*)", r, re.I)
    if not m or m.groups() == (b"", b""): return 200, BIG
    a, b = m.groups()
    if not a: return (206, BIG[max(0, size - int(b)):]) if int(b) else (416, b"")
    if b and int(b) < int(a): return 200, BIG
    return (206, BIG[int(a):int(b) + 1 if b else size]) if int(a) < size else (416, b"")


def cases(say, start, d, linux):
    v = start(); G1 = b"GET /x HTTP/1.1\r\n" + HOST + b"\r\n"
    shown = "GET\n/x\n-\n-\nlocalhost".encode()
    ok = lambda: v.ask(G1).endswith(b"\r\n\r\n" + shown)

    def descriptors():
        pid = subprocess.run(["pgrep", "-f", "^%s localhost 0$" % re.escape(os.path.join(d, "main"))], capture_output=True, text=True).stdout.split()
        return len(os.listdir("/proc/%s/fd" % pid[0])) if len(pid) == 1 else None
    before = linux and descriptors()      # with the two that listen

    # requests
    r = v.get(b"/x", b"if-modified-since:  Thu, 17 Dec 2026 09:22:34 GMT \t", b"RANGE:bytes=1-2", b"X-Other: \xff\t")
    say(full(r) == 200 and r[2].decode() == "GET\n/x\nThu, 17 Dec 2026 09:22:34 GMT\nbytes=1-2\nlocalhost" and r[1]["content-type"] == "text/plain;charset=utf-8", "the method, the path and the three headers", r)
    r = parse(v.ask(b"GET /x HTTP/1.0\r\n\r\n")); say(full(r) == 200 and r[2] == b"GET\n/x\n-\n-\n-", "HTTP/1.0 without headers", r)
    r = v.get(b"/x", method=b"HEAD"); say(r[0] == 200 and r[1]["content-length"] == str(len(shown) + 1) and r[2] == b"", "HEAD: the length, no body", r)
    r = v.get(b"/file/big.bin", method=b"HEAD"); say(r[0] == 200 and r[1]["content-length"] == str(len(BIG)) and r[2] == b"", "HEAD of a file", r)
    r = v.get(b"/304"); say(r[0] == 304 and "content-length" not in r[1] and r[2] == b"", "304 has no body and no length", r)
    r = v.get(b"/empty"); say(full(r) == 200, "an empty body", r)
    r = v.get(b"/big"); say(full(r) == 200 and r[2] == b"0123456789" * 300000, "3 MB of text", (r[0], len(r[2])))
    for target, path in PATHS:
        r = v.get(target); got = r[2].decode(errors="replace")[4:-len("\n-\n-\nlocalhost")]
        say(full(r) == 200 and got == path, "the path of %r" % target, (r[0], got))
    for name, data, status in BAD:
        r = parse(v.ask(data)); say(full(r) == status or name.startswith("HEAD") and r[0] == status and r[2] == b"", "refused: " + name, r)
    r = v.get(b"/", method=b"PUT"); say(r[1].get("allow") == "GET, HEAD", "405 says what is allowed", r)
    say(ok(), "it still answers")

    # cut at every byte; byte by byte
    long = b"GET /x?q HTTP/1.1\r\n" + HOST + b"X-A: b\r\n\r\n"; bad = []
    for i in range(1, len(long)):
        with v.connect() as s:
            s.sendall(long[:i]); time.sleep(0.004); s.sendall(long[i:])
            if not rest(s).endswith(b"\r\n\r\n" + shown): bad.append(i)
    say(not bad, "a request in two parts, cut at each of %d places" % (len(long) - 1), bad)
    with v.connect() as s:
        for i in range(len(long)): s.sendall(long[i:i + 1]); time.sleep(0.002)
        r = rest(s)
    say(r.endswith(shown), "a request byte by byte", r)
    bad = []
    for i in range(0, len(long)):
        with v.connect() as s:
            s.sendall(long[:i]); s.shutdown(socket.SHUT_WR); r = rest(s)
            if r != b"": bad.append((i, r))
    say(not bad, "a request that ends at each place: closed without an answer", bad)
    with v.connect() as s: s.sendall(long); s.shutdown(socket.SHUT_WR); r = rest(s)
    say(r.endswith(shown), "a client that closes its side after the request gets the answer", r)

    # length
    line = b"GET /x HTTP/1.1\r\n" + HOST + b"X: "
    for n, status in ((16384, 200), (16385, 431)):
        r = parse(v.ask(line + b"a" * (n - len(line) - 4) + b"\r\n\r\n")); say(full(r) == status, "a head of %d bytes: %d" % (n, status), r)
    r = parse(v.ask(b"GET /" + b"a" * 100000)); say(full(r) == 431, "100 kB without a line end", r)
    r = parse(v.ask(G + b"".join(b"X%d: y\r\n" % i for i in range(5000)))); say(full(r) == 431, "5000 headers", r)
    r = parse(v.ask(G + HOST + b"X:y\r\n" * 3000 + b"\r\n")); say(full(r) == 200, "3000 headers in 16 kB", r[:2])
    path = b"/" + b"%61" * 5000; r = v.get(path); say(full(r) == 200 and b"a" * 5000 in r[2], "a path of 15 kB", r[:2])

    # one answer for each connection, and the bytes behind a request do not cost the answer
    r = v.ask(G1 + b"GET /y HTTP/1.1\r\n" + HOST + b"\r\n"); say(r.count(b"HTTP/1.1 ") == 1 and r.endswith(shown), "two requests at once: the first is answered", r)
    r = v.ask(G1 * 2000); say(r.count(b"HTTP/1.1 ") == 1 and r.endswith(shown), "2000 requests at once", r[:200])
    r = parse(v.ask(b"POST / HTTP/1.1\r\n" + HOST + b"Content-Length: 3000000\r\n\r\n" + b"x" * 3000000)); say(full(r) == 405, "POST with 3 MB: the 405 arrives", r)
    r = parse(v.ask(b"\x00" * 3000000)); say(full(r) == 400, "3 MB of NUL: the 400 arrives", r)

    # answers that Firmiana gives wrongly
    r = v.get(b"/none"); say(full(r) == 500, "a request that Firmiana does not answer", r)
    for target, text in ((b"/header/a%0d%0aX-Evil:%20b", "a control character in a header"), (b"/name/a%20b", "not a header"), (b"/name/", "not a header"), (b"/name/content-length", "writes itself"),
                         (b"/name/Connection", "writes itself"), (b"/status/99", "from 200 to 599"), (b"/status/600", "from 200 to 599"), (b"/part/-1", "does not have"), (b"/part/100000", "does not have")):
        r = v.get(target); say(full(r) == 404 and text in r[2].decode() and "x-evil" not in r[1], "refused: the answer of %s" % target.decode(), r)
    r = v.get(b"/header/%C3%A9"); say(full(r) == 200 and r[1]["x-test"].encode("latin1").decode() == "é", "a header that is not ASCII", r)
    r = v.get(b"/status/599"); say(full(r) == 599, "a status without a name", r)

    # files
    r = v.get(b"/file/big.bin"); say(full(r) == 200 and r[2] == BIG, "a file", (r[0], len(r[2])))
    r = v.get(b"/file/nothing"); say(full(r) == 200, "an empty file", r)
    r = v.get("/file/na%C3%AFve%20%CE%BB.txt".encode()); say(full(r) == 200 and r[2] == b"text", "a file name that is not ASCII", r)
    for name, text in ((b"missing", "does not exist"), (b"folder", "inappropriate type"), (b"", "does not exist")) + (((b"pipe", "invalid argument"), (b"secret", "permission denied")) if linux else ((b"NUL", ""), (b"CON", ""))):
        r = v.get(b"/file/" + name); say(full(r) == 404 and text in r[2].decode(), "no file: %r" % name.decode(), r)
    for h in RANGES:
        status, part = wanted(h); r = v.get(b"/file/big.bin", b"Range: " + h); at = BIG.find(part) if len(part) > 300 else None
        place = r[1].get("content-range", ""); m = re.fullmatch(r"bytes (\d+)-(\d+)/%d" % len(BIG), place)
        fine = place == "bytes */%d" % len(BIG) if status == 416 else m and BIG[int(m.group(1)):int(m.group(2)) + 1] == part if status == 206 else place == ""
        say(full(r) == status and r[2] == part and fine, "Range: %s" % h.decode(), (r[0], r[1], len(r[2])))
    r = v.get(b"/file/nothing", b"Range: bytes=0-"); say(full(r) == 416, "a Range of an empty file", r)
    r = v.get(b"/file/huge", b"Range: bytes=5000000000-5000000003", timeout=60); say(full(r) == 206 and r[2] == b"mark", "a Range behind 4 GB", r)

    # several clients
    t = time.time(); all_ = [v.connect() for _ in range(100)]
    for s in all_: s.sendall(G1)
    answers = []
    for s in all_:
        try: answers.append(rest(s))
        except OSError as e: answers.append(repr(e).encode())
        s.close()
    say(all(x.endswith(shown) for x in answers), "100 connections at once, all answered", "%d of 100 in %.1f s" % (sum(x.endswith(shown) for x in answers), time.time() - t))
    quiet = [v.connect() for _ in range(64)]; time.sleep(0.1); t = time.time(); good = ok(); took = time.time() - t
    say(good and took < HEAD * 0.75, "64 silent connections: the 65th is answered, before their time is over", "%.2f s" % took)
    for s in quiet: s.close()
    one = v.connect(); t = time.time(); good = ok(); took = time.time() - t; r = rest(one); gone = time.time() - t; one.close()
    say(good and took < 0.5 and r == b"" and HEAD * 0.7 < gone < HEAD * 2, "a silent connection ends after its time, others do not wait for it", "%.2f s, %.2f s, %r" % (took, gone, r))
    with v.connect() as s: s.sendall(G); t = time.time(); r = parse(rest(s)); gone = time.time() - t
    say(full(r) == 408 and HEAD * 0.7 < gone < HEAD * 2, "half a request: 408 after its time", (gone, r))
    with v.connect() as s:
        t = time.time(); n = 0
        try:
            while time.time() - t < HEAD * 3: s.sendall(b"GET /"[n:n + 1] or b"a"); n += 1; time.sleep(0.1)
        except OSError: pass
    say(time.time() - t < HEAD * 2 + PARTING, "a byte now and then does not buy more time", "%.2f s" % (time.time() - t))

    # a client that reads slowly, one that does not read, and others beside them
    slow = v.connect(buffer=4096); slow.sendall(b"GET /file/large.bin HTTP/1.1\r\n" + HOST + b"\r\n"); stuck = v.connect(buffer=4096); stuck.sendall(b"GET /file/large.bin HTTP/1.1\r\n" + HOST + b"\r\n"); got = [slow.recv(100)]; worst = 0
    for i in range(20):
        t = time.time(); good = ok(); worst = max(worst, time.time() - t, 0 if good else 99); got.append(slow.recv(1000)); time.sleep(0.05)
    say(worst < 0.5, "20 others beside a slow and a stuck reader of 40 MB", "the slowest: %.2f s" % worst)
    r = parse(b"".join(got) + rest(slow)); slow.close(); say(full(r) == 200 and len(r[2]) == 40000000 and r[2] == LARGE, "the slow reader gets all of it", (r[0], len(r[2])))
    time.sleep(WRITE + 0.7); n = 0
    try:
        while True:
            b = stuck.recv(1 << 16)
            if not b: break
            n += len(b)
    except OSError: pass
    stuck.close(); say(n < 40000000, "the one that did not read is cut off", n)

    fast = v.connect(); fast.sendall(b"GET /file/huge HTTP/1.1\r\n" + HOST + b"\r\n"); n = [0]; worst = 0
    def drain():
        try:
            while n[0] >= 0: n[0] += len(fast.recv(1 << 20)) or -1 << 62
        except OSError: pass
    reader = threading.Thread(target=drain); reader.start(); time.sleep(0.1)
    for i in range(5): t = time.time(); good = ok(); worst = max(worst, time.time() - t, 0 if good else 99); time.sleep(0.05)
    say(worst < 0.5 and n[0] > 1 << 20, "5 others beside a fast reader of 5 GB", (worst, n[0])); reset(fast); n[0] = -1; reader.join()

    # clients that go away
    for name, data in (("without a request", b""), ("in a request", G[:9]), ("after a request", G1), ("after a request for 3 MB", b"GET /big HTTP/1.1\r\n" + HOST + b"\r\n"), ("while Firmiana works", b"GET /busy HTTP/1.1\r\n" + HOST + b"\r\n")):
        for how, wait, go in (("close", 0, socket.socket.close), ("reset", 0, reset), ("reset later", 0.05, reset)):
            s = v.connect(); data and s.sendall(data); time.sleep(wait); go(s)
        say(ok(), "clients gone %s (close, reset)" % name)
    s = v.connect(); s.sendall(b"GET /file/large.bin HTTP/1.1\r\n" + HOST + b"\r\n"); s.recv(100000); reset(s); say(ok(), "a client gone in the middle of a file")
    shutil.copy(os.path.join(d, "large.bin"), os.path.join(d, "short.bin")); s = v.connect(buffer=4096); s.sendall(b"GET /file/short.bin HTTP/1.1\r\n" + HOST + b"\r\n"); first = s.recv(100)
    try: os.truncate(os.path.join(d, "short.bin"), 1000000)
    except OSError: pass
    try: r = parse(first + rest(s))
    except OSError: r = (200, {"content-length": "40000000"}, b"")
    s.close(); say(r[0] == 200 and r[1]["content-length"] == "40000000" and len(r[2]) < 40000000 and ok(), "a file that becomes shorter: the client sees it, the server goes on", (r[0], len(r[2])))

    # while Firmiana works
    half = v.connect(); half.sendall(G1[:20]); time.sleep(0.1); s = v.connect(); s.sendall(b"GET /busy HTTP/1.1\r\n" + HOST + b"\r\n"); time.sleep(0.1); t = time.time(); good = ok(); took = time.time() - t
    r = parse(rest(s)); time.sleep(HEAD * 0.7); half.sendall(G1[20:]); h = rest(half); s.close(); half.close()
    say(good and took < 5 and full(r) == 200 and h.endswith(shown), "a request during a long answer waits, and its time stands still", (took, r, h))

    # nonsense: changed requests; the server lives, and what it says is HTTP
    rng = random.Random(4); bad = []; seeds = [G1, long, b"GET /file/big.bin?x HTTP/1.1\r\n" + HOST + b"Range: bytes=5-9\r\nIf-Modified-Since: x\r\n\r\n", b"HEAD /%41%2e HTTP/1.0\r\n\r\n"]
    for i in range(1500 if linux else 400):
        x = bytearray(rng.choice(seeds))
        for _ in range(rng.randint(1, 6)):
            k = rng.randrange(5); at = rng.randrange(len(x))
            if k == 0: x[at] = rng.randrange(256)
            elif k == 1: del x[at:at + rng.randint(1, 8)]
            elif k == 2: x[at:at] = rng.choice([b"\r\n", b"%", b":", b" ", b"\x00", b"\n", b"\r", b"/", b"?", b"Host: a\r\n", b"Range:", b"\xc3", b"\r\n\r\n", b"%0"])
            elif k == 3: x[at:at] = x[at:at + rng.randint(1, 30)]
            else: x[at] ^= 1 << rng.randrange(8)
            if not x: x = bytearray(b"G")
        if b"/stop" in x: continue
        try:
            with v.connect() as s: s.sendall(x); s.shutdown(socket.SHUT_WR); r = rest(s)
        except OSError as e: r = repr(e).encode()
        if r and parse(r)[0] == 0: bad.append((bytes(x), r[:200]))
    say(not bad and ok(), "requests changed at random", bad[:3])
    if linux:
        time.sleep(PARTING + 0.3); now = descriptors(); say(now == before, "no descriptor is left open", (before, now))

    # the end: a large answer on its way is finished, the port is free at once
    s = v.connect(buffer=65536); s.sendall(b"GET /file/large.bin HTTP/1.1\r\n" + HOST + b"\r\n"); first = s.recv(100); idle = v.connect(); port = v.port
    last = threading.Thread(target=lambda: v.get(b"/stop")); last.start(); r = parse(first + rest(s)); s.close(); last.join(); end = v.end(); idle.close()
    say(full(r) == 200 and len(r[2]) == 40000000 and end == (0, "closed"), "close: the answer on its way arrives, exit code 0", (r[0], len(r[2]), end))
    said = v.said(); say(not re.search(r"Sanitizer|runtime error", said), "nothing on stderr from the sanitizers", said[-3000:])
    v = start(port=port); say(v.port == port, "the same port again at once", v.said()); v.stop()


def posts(say, start, linux):
    """PG-3: POST after allowPosts (bodies of at most 1000 bytes): what Firmiana gets, and what C refuses"""
    v = start(extra=["posts"])
    P = b"POST /echo HTTP/1.1\r\n" + HOST
    def post(body, *headers, length=True):
        return parse(v.ask(P + b"".join(h + b"\r\n" for h in headers) + (b"Content-Length: %d\r\n" % len(body) if length else b"") + b"\r\n" + body))
    body = "héllo, wörld λ".encode()
    r = post(body, b"Origin: http://127.0.0.1:1", b"Authorization: Bearer abc")
    say(r[0] == 200 and r[2] == b"POST\nhttp://127.0.0.1:1\nBearer abc\n%d\n" % len(body.decode()) + body, "posts: a body, Origin, Authorization", r)
    r = post(b"")
    say(r[0] == 200 and r[2] == b"POST\n-\n-\n0\n", "posts: an empty body", r)
    r = post(b"x" * 1000)
    say(r[0] == 200 and r[2].endswith(b"\n1000\n" + b"x" * 1000), "posts: 1000 bytes, the most", r[:2])
    for name, data, want in [
        ("no Content-Length", P + b"\r\nabc", 411), ("1001 bytes", P + b"Content-Length: 1001\r\n\r\n" + b"x" * 1001, 413),
        ("a huge length", P + b"Content-Length: 99999999999999999999999999\r\n\r\n", 413), ("chunked", P + b"Transfer-Encoding: chunked\r\nContent-Length: 3\r\n\r\nabc", 400),
        ("a length that is no number", P + b"Content-Length: 3a\r\n\r\nabc", 400), ("a negative length", P + b"Content-Length: -1\r\n\r\n", 400),
        ("an empty length", P + b"Content-Length:\r\n\r\n", 400), ("two lengths", P + b"Content-Length: 3\r\nContent-Length: 3\r\n\r\nabc", 400),
        ("two Origins", P + b"Origin: a\r\nOrigin: b\r\nContent-Length: 0\r\n\r\n", 400), ("NUL in the body", P + b"Content-Length: 3\r\n\r\na\x00b", 400),
        ("bad UTF-8 in the body", P + b"Content-Length: 3\r\n\r\na\xffb", 400), ("half a letter at the end", P + b"Content-Length: 2\r\n\r\na\xc3", 400),
        ("an Origin that is not ASCII", P + b"Origin: \xc3\xa9\r\nContent-Length: 0\r\n\r\n", 400), ("PUT", b"PUT /echo HTTP/1.1\r\n" + HOST + b"Content-Length: 0\r\n\r\n", 405)]:
        r = parse(v.ask(data))
        say(r[0] == want and full(r) == want and (want != 405 or r[1].get("allow") == "GET, HEAD, POST"), "posts: %s is %d" % (name, want), r)
    r = parse(v.ask(P + b"Content-Length: 3\r\n\r\nabcdef"))
    say(r[0] == 200 and r[2] == b"POST\n-\n-\n3\nabc", "posts: bytes after the body are not the body", r)
    r = parse(v.ask(b"GET /echo HTTP/1.1\r\n" + HOST + b"Origin: o\r\nContent-Length: 3\r\n\r\nabc"))
    say(r[0] == 200 and r[2] == b"GET\no\n-\n0\n", "posts: GET with a body: no body for Firmiana", r)
    # the body in pieces, slowly but within the time; cut at every byte; too slow
    with v.connect() as s:
        s.sendall(P + b"Content-Length: 40\r\n\r\n")
        for i in range(4): time.sleep(0.2); s.sendall(b"0123456789")
        r = parse(rest(s))
    say(r[0] == 200 and r[2].endswith(b"\n40\n" + b"0123456789" * 4), "posts: a body in four pieces", r)
    whole = P + b"Content-Length: 12\r\n\r\nhello world!"
    for cut in range(len(whole) - 12, len(whole)):
        with v.connect() as s: s.sendall(whole[:cut])
    with v.connect() as s:
        s.sendall(whole[:-5]); time.sleep(HEAD + 1.0); r = parse(rest(s))
    say(r[0] == 408, "posts: a body that does not come is 408", r)
    for i in range(30):
        with v.connect() as s: s.sendall(whole[:len(whole) - 12 + random.randrange(12)]); reset(s)
    r = post(b"still here")
    say(r[0] == 200 and r[2].endswith(b"still here"), "posts: still served after cut bodies and resets", r)
    code, out = v.stop()
    said = v.said()
    say(code == 0 and "ERROR" not in said and "runtime error" not in said, "posts: ends cleanly, nothing from the sanitizers", said[-1500:])


def addresses(say, start, linux):
    """localhost and ::1, a port in use, addresses that are none"""
    def reached(v, host):
        try: return v.get(b"/x", host=host, timeout=10)[0] == 200
        except OSError: return False
    v = start()
    s = socket.create_connection(("localhost", v.port), 10); first = s.getpeername()[0]; s.sendall(b"GET /x HTTP/1.1\r\n" + HOST + b"\r\n"); r = parse(rest(s)); s.close()
    say(r[0] == 200, "http://localhost:PORT (here %s first)" % first, r)
    say(reached(v, "::1") and reached(v, "127.0.0.1"), "localhost: on ::1 and on 127.0.0.1")
    other = [a for a in subprocess.run(["hostname", "-I"], capture_output=True, text=True).stdout.split() if ":" not in a][:1]
    for a in other:
        try: c = socket.create_connection((a, v.port), 3); c.close(); seen = True
        except OSError: seen = False
        say(not seen, "localhost: not on this computer's address in the network")
    for address, where in (("localhost", "127.0.0.1"), ("127.0.0.1", "127.0.0.1"), ("::1", "[::1]")):
        w = start(address, v.port); said = w.said(); say(w.port is None and w.p.returncode == 1 and "%s:%d: listen: resource busy (Address already in use)" % (where, v.port) in said, "a port in use: " + address, said)
    v.stop()
    v = start("127.0.0.1"); say(reached(v, "127.0.0.1") and not reached(v, "::1"), "127.0.0.1 is that address alone")
    v.stop()
    v = start("::1"); say(reached(v, "::1") and not reached(v, "127.0.0.1"), "::1 is that address alone"); v.stop()
    # another program has the port, of ::1 only: localhost must not be half ours
    s = socket.socket(socket.AF_INET6); s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1); s.bind(("::1", 0)); s.listen(); port = s.getsockname()[1]
    w = start("localhost", port); said = w.said(); say(w.port is None and "[::1]:%d: listen: resource busy" % port in said, "another program has the port of ::1: an error, not its pages", said); s.close()
    for address, port, text in (("example", 0, "example: listen: invalid argument (not an IP address, and not localhost)"), ("", 0, "not an IP address"), ("999.1.1.1", 0, "not an IP address"), ("127.0.0.1:80", 0, "not an IP address"), ("[::1]", 0, "not an IP address"),
                                ("a" * 5000, 0, "not an IP address"), ("192.0.2.1", 0, "192.0.2.1:0: listen: unsupported operation (Cannot assign requested address)"), ("localhost", 65536, "a port is a number"), ("localhost", -1, "a port is a number")):
        w = start(address, port); said = w.said(); say(w.port is None and w.p.returncode == 1 and text in said, "an address that is none: %s %d" % (address[:20], port), said)
    if linux and int(open("/proc/sys/net/ipv4/ip_unprivileged_port_start").read()) > 1:
        w = start("localhost", 1); said = w.said(); say(w.port is None and "permission denied" in said, "a port that needs rights", said)


LARGE = bytes(range(256)) * 156250


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True); ap.add_argument("--work", default=os.path.join(os.environ.get("TMPDIR", "/tmp"), "t5serve")); ap.add_argument("--only", default="linux,wine"); ap.add_argument("--keep", action="store_true")
    ap.add_argument("--mingw", default=os.path.join(os.environ.get("FIRMIANA_MINGW") or os.path.join(os.path.dirname(ROOT), "tools", "llvm-mingw-20261202"), "bin", "x86_64-w64-mingw32-clang"))
    a = ap.parse_args(); a.only = a.only.split(","); work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True)
    made = build(a, work)
    if made is None: print("FAIL t5serve: ServeMain.fmn does not compile"); print(open(os.path.join(work, "build.log"), errors="replace").read()[-4000:])
    counts = {}; failed = 0 if made is not None else 1
    for system in a.only:
        cmd = (made or {}).get(system)
        if cmd is None: counts[system] = "SKIP"; continue
        if not cmd: failed += 1; counts[system] = "0 checks"; print("FAIL t5serve %s: the C compiler" % system); print(open(os.path.join(work, "build.log"), errors="replace").read()[-4000:]); continue
        d = os.path.join(work, system); shutil.rmtree(d, ignore_errors=True); os.makedirs(os.path.join(d, "folder")); results = []
        for name, data in (("big.bin", BIG), ("nothing", b""), ("naïve λ.txt", b"text"), ("large.bin", LARGE)): open(os.path.join(d, name), "wb").write(data)
        with open(os.path.join(d, "huge"), "wb") as f: f.seek(5000000000); f.write(b"mark")
        if system == "linux": os.mkfifo(os.path.join(d, "pipe")); open(os.path.join(d, "secret"), "w").close(); os.chmod(os.path.join(d, "secret"), 0); shutil.copy(cmd[0], os.path.join(d, "main")); cmd = [os.path.join(d, "main")]
        env = dict(os.environ, ASAN_OPTIONS="detect_leaks=1:abort_on_error=0", UBSAN_OPTIONS="print_stacktrace=1", WINEDEBUG="-all", WINEPREFIX=os.environ.get("WINEPREFIX") or os.path.join(work, "prefix"))
        running = []
        def start(address="localhost", port=0, extra=()): v = Server(cmd, d, env, address, port, extra); running.append(v); return v
        def say(good, what, more=""):
            results.append(bool(good))
            if not good: print("FAIL t5serve %s: %s\n    %s" % (system, what, str(more)[:1500]), flush=True)
        t = time.time()
        for part in (lambda: cases(say, start, d, system == "linux"), lambda: posts(say, start, system == "linux"), lambda: addresses(say, start, system == "linux")):
            try: part()
            except Exception as e:
                import traceback
                say(False, "stopped: %r" % e, traceback.format_exc() + (running[-1].said()[-1500:] if running else ""))
            for v in running:
                if v.p.poll() is None: v.p.terminate(); v.p.wait()
        print("%s: %d checks, %d failed, %.0f s" % (system, len(results), results.count(False), time.time() - t), flush=True)
        counts[system] = "%d checks" % len(results); failed += results.count(False)
    if "wine" in a.only: subprocess.run(["wineserver", "-k"], env=dict(os.environ, WINEPREFIX=os.environ.get("WINEPREFIX") or os.path.join(work, "prefix")), capture_output=True) if not os.environ.get("WINEPREFIX") and shutil.which("wineserver") else None
    if not a.keep: shutil.rmtree(work, ignore_errors=True)
    print("t5serve: %s, %d failed" % (", ".join("%s %s" % (k, v) for k, v in counts.items()), failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
