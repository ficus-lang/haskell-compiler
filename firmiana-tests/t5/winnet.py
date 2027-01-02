"""winnet.py (WIN-D2): the network of winsmoke.py, all of it on this computer: certificates, a server, a proxy and a package site.

Certs   a root of our own and what it signed: a good certificate, one for another name, an expired one; and one that signed itself
Server  an HTTP or HTTPS server with the answers that t5_http.c must tell apart (PATHS below)
Proxy   an HTTP proxy, with or without a login. CONNECT package.elm-lang.org:443 and github.com:443 end here: it answers for them with
        the certificate it was given and the files of Site, so a compiler that asks for packages never leaves this computer
Site    the parts of package.elm-lang.org that the compiler reads, made from a filled package cache"""
import base64, gzip, hashlib, http.server, io, json, os, socket, ssl, subprocess, threading, zipfile

NAMES = "DNS:package.elm-lang.org,DNS:github.com,DNS:localhost"


class Certs:
    def __init__(self, d):
        self.d = d; os.makedirs(d, exist_ok=True)
        def run(*a): subprocess.run(["openssl"] + list(a), cwd=d, check=True, capture_output=True)
        run("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.pem", "-subj", "/CN=winnet test root", "-days", "2",
            "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign,cRLSign")
        run("x509", "-in", "ca.pem", "-outform", "DER", "-out", "ca.der")
        # the expired one is signed by `openssl ca`: `x509 -not_before` needs OpenSSL 3.4, and Ubuntu 24.04 has 3.0
        open(os.path.join(d, "ca.cnf"), "w").write("[ca]\ndefault_ca=d\n[d]\ndatabase=index.txt\nserial=ca.srl\nnew_certs_dir=.\ndefault_md=sha256\npolicy=p\n[p]\ncommonName=supplied\n")
        open(os.path.join(d, "index.txt"), "w").close()
        for name, san in (("good", NAMES), ("wrong", "DNS:example.org"), ("expired", NAMES)):
            open(os.path.join(d, name + ".ext"), "w").write("subjectAltName=%s\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n" % san)
            run("req", "-newkey", "rsa:2048", "-nodes", "-keyout", name + ".key", "-out", name + ".csr", "-subj", "/CN=" + name)
            if name != "expired": run("x509", "-req", "-in", name + ".csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-CAcreateserial", "-out", name + ".pem", "-extfile", name + ".ext", "-days", "1")
            else: run("ca", "-batch", "-config", "ca.cnf", "-create_serial", "-notext", "-cert", "ca.pem", "-keyfile", "ca.key", "-in", name + ".csr", "-out", name + ".pem", "-extfile", name + ".ext", "-startdate", "20240101000000Z", "-enddate", "20240201000000Z")
        run("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "self.key", "-out", "self.pem", "-subj", "/CN=localhost", "-days", "1", "-addext", "subjectAltName=" + NAMES)

    def context(self, name):
        c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        c.load_cert_chain(os.path.join(self.d, name + ".pem"), os.path.join(self.d, name + ".key"))
        return c


# what Server answers: path -> (code, reason, headers, body); a few are done by hand in do()
BIG = bytes(i * 7 % 251 for i in range(300000))
PATHS = {
    "/ok": (200, "OK", {}, b"hello \0\xff"), "/empty": (200, "OK", {}, b""), "/big": (200, "OK", {}, BIG),
    "/gzip": (200, "OK", {"Content-Encoding": "gzip"}, gzip.compress(b"unpacked " * 5000, mtime=0)), "/badgzip": (200, "OK", {"Content-Encoding": "gzip"}, b"no gzip at all"),
    "/missing": (404, "Not Found Here", {}, b"x" * 3000), "/broken": (500, "", {}, b"sorry"),
    "/r301": (301, "Moved Permanently", {"Location": "/ok"}, b"gone"), "/rel": (302, "Found", {"Location": "a/../ok?x=1#f"}, b""), "/r303": (303, "See Other", {"Location": "/echo"}, b""),
    "/r307": (307, "Temporary Redirect", {"Location": "/echo"}, b""), "/loop": (302, "Found", {"Location": "/loop"}, b""), "/ftp": (302, "Found", {"Location": "ftp://localhost/x"}, b""),
    "/nowhere": (302, "Found", {}, b"no location")}


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def answer(self, code, reason, headers, body):
        self.send_response(code, reason)
        for k, v in headers.items(): self.send_header(k, v)
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)

    def do(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        path = self.path
        self.server.seen.append("%s %s" % (self.command, path))
        if path.startswith(("http://", "https://")): path = "/" + path.split("/", 3)[3]      # asked as a proxy (Wine: also in the tunnel)
        path = path.split("?")[0]
        site = getattr(self.server, "site", None)
        if self.server.login and self.headers.get("Proxy-Authorization") != "Basic " + base64.b64encode(self.server.login.encode()).decode():
            return self.answer(407, "Proxy Authentication Required", {"Proxy-Authenticate": 'Basic realm="t"'}, b"who?")
        if path == "/echo": return self.answer(200, "OK", {}, ("%s %s %s %s %s" % (self.command, path, self.headers.get("User-Agent"), self.headers.get("Accept-Encoding"), self.headers.get("Content-Length"))).encode())
        if path == "/chunked":
            self.send_response(200); self.send_header("Transfer-Encoding", "chunked"); self.end_headers()
            for i in range(0, len(BIG), 50000): self.wfile.write(b"%x\r\n" % len(BIG[i:i + 50000]) + BIG[i:i + 50000] + b"\r\n")
            return self.wfile.write(b"0\r\n\r\n")
        if path in ("/short", "/nothing"):
            if path == "/short": self.wfile.write(b"HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\nonly this")
            self.close_connection = True; return
        if site and path.startswith("/all-packages/since/"):
            return self.answer(200, "OK", {}, json.dumps(site.news if int(path.split("/")[-1]) <= site.base else []).encode())
        if site and path in site.files: return self.answer(200, "OK", {}, site.files[path])
        self.answer(*PATHS.get(path, (404, "Not Found", {}, b"")))
    do_GET = do_POST = do

    def do_CONNECT(self):
        self.server.seen.append("CONNECT " + self.path)
        if self.server.login and self.headers.get("Proxy-Authorization") != "Basic " + base64.b64encode(self.server.login.encode()).decode():
            return self.answer(407, "Proxy Authentication Required", {"Proxy-Authenticate": 'Basic realm="t"'}, b"who?")
        if self.path not in ("package.elm-lang.org:443", "github.com:443"): return self.answer(502, "Bad Gateway", {}, b"")
        self.wfile.write(b"HTTP/1.1 200 Connection established\r\n\r\n")
        inner = type("Inner", (), {"seen": self.server.seen, "login": None, "site": self.server.site})()
        try: Handler(self.server.context.wrap_socket(self.connection, server_side=True), self.client_address, inner)
        except (ssl.SSLError, OSError): pass                                       # the client did not like the certificate
        self.close_connection = True


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True
    def __init__(self, context=None, tls=False, login=None, site=None):
        super().__init__(("127.0.0.1", 0), Handler)
        self.seen = []; self.login = login; self.site = site; self.context = context
        if tls: self.socket = context.wrap_socket(self.socket, server_side=True, do_handshake_on_connect=False)
        threading.Thread(target=self.serve_forever, daemon=True).start()
    def handle_error(self, request, client_address): pass
    @property
    def port(self): return self.server_address[1]


def free_port():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close()
    return p


def archive(root, files, links=()):
    """a zip as GitHub makes it: the folder first. files: [(path, bytes)], links: the paths that are symbolic links"""
    b = io.BytesIO()
    with zipfile.ZipFile(b, "w", zipfile.ZIP_DEFLATED) as z:
        def put(path, data):
            i = zipfile.ZipInfo(path, (2020, 1, 1, 0, 0, 0)); i.create_system = 3; i.compress_type = zipfile.ZIP_DEFLATED
            i.external_attr = (0o120777 if path[len(root):] in links else 0o40755 if path.endswith("/") else 0o100644) << 16
            i.filename = path                                                       # ZipInfo cuts a name at a NUL and knows no \\
            z.writestr(i, data)
        put(root, b"")
        for path, data in files: put(root + path, data)
    return b.getvalue()


class Site:
    def __init__(self, cache, packages):
        """cache: .../0.19.3/packages; packages: [(name, version)]. news: what a client hears that knows at most `base` versions (newest
        first, "author/name@1.0.0"); nothing unless somebody sets them"""
        self.files = {}; known = {}; self.news = []; self.base = 0
        for name, version in packages:
            d = os.path.join(cache, name, version); files = []
            for where, dirs, names in os.walk(d):
                dirs.sort(); rel = os.path.relpath(where, d).replace(os.sep, "/")
                if rel != "." and rel.split("/")[0] == "src": files.append((rel + "/", b""))
                for f in sorted(names):
                    if rel != "." or f in ("LICENSE", "README.md", "elm.json"): files.append(((rel + "/" if rel != "." else "") + f, open(os.path.join(where, f), "rb").read()))
            self.add(name, version, archive("%s-%s/" % (name.split("/")[1], version), sorted(files)), open(os.path.join(d, "elm.json"), "rb").read(),
                     open(os.path.join(d, "docs.json"), "rb").read() if os.path.exists(os.path.join(d, "docs.json")) else None)
            known.setdefault(name, []).append(version)
        self.files["/all-packages"] = json.dumps(known).encode()

    def add(self, name, version, data, elm_json, docs=None):
        zipball = "/%s/zipball/%s/" % (name, version)
        self.files[zipball] = data
        at = "/packages/%s/%s/" % (name, version)
        self.files[at + "elm.json"] = elm_json
        if docs is not None: self.files[at + "docs.json"] = docs
        self.files[at + "endpoint.json"] = json.dumps({"url": "https://github.com" + zipball, "hash": hashlib.sha1(data).hexdigest()}).encode()


def build(work, cc, tool, root, extra, name):
    """winnet.c with t5_http.c for one system; the program, or the compiler's output as an error"""
    exe = os.path.join(work, name); kernel = os.path.join(tool, "kernel")
    files = [os.path.join(kernel, f) for f in (["t5_http.c"] if name == "winnet" else ["t5_http.c", "t5_win_http.c", "t5_win_zip.c", "t5_win_fs.c", "t5_win_proc.c"])]
    subprocess.run([cc, "-O1", "-w", "-I" + os.path.join(root, "runtime"), "-I" + kernel, os.path.join(root, "firmiana-tests", "t5", "winnet.c")] + files + ["-o", exe] + extra, check=True)
    return exe


def transport(say, run, certs, short=False):
    """say(ok, text, detail); run(system, args, env) -> stdout of winnet. Every case: what Windows says is what Linux says"""
    plain, tls = Server(), {k: Server(certs.context(k), tls=True) for k in ("good", "wrong", "expired", "self")}
    proxy, locked = Server(), Server(login="us er:p:%&")
    here = "http://localhost:%d" % plain.port
    def both(name, method, urls, env={}, good=None):
        got = {k: run(k, ["fetch", method] + urls, env).split("\n")[:-1] for k in ("win", "ref")}
        for i, u in enumerate(urls):
            a, b = (got[k][i] if i < len(got[k]) else "(nothing)" for k in ("win", "ref"))
            say(a == b and (good is None or a == good), "net %s %s: equal" % (name, u.replace(str(plain.port), "PORT")), "win: %s\nref: %s" % (a[:600], b[:600]))
    both("GET", "GET", [here + p for p in list(PATHS) + ["/echo", "/chunked", "/short", "/nothing", "/ok?a=%20b&c=d#e", "/ok#only"]] + [here, "http://localhost:%d/" % free_port(), "http://no-such-host.invalid/", "ftp://localhost/", "http://", "http://a b/", ""])
    both("POST", "POST", [here + p for p in ("/echo", "/r301", "/r303", "/r307")])
    at = {k: "https://localhost:%d/ok" % s.port for k, s in tls.items()}
    for k in ("self",) if short else ("wrong", "expired", "self"):                                        # Wine does not tell what is wrong: "SSL connect error"; Windows does
        a, b = (run(w, ["fetch", "GET", at[k]], {}) for w in ("win", "ref"))
        say(a in (b, "\\01O\\00SSL connect error\n") and b == "\\01O\\00SSL peer certificate or SSH remote key was not OK\n", "net certificate %s: refused" % k, a + b)
    say(not any("/ok" in x for k in ("wrong", "expired", "self") for x in tls[k].seen), "net: nothing was sent to a server with a bad certificate")
    say(run("win", ["fetch", "GET", at["good"]], {}) == "\\00hello \\00\\ff\n", "net certificate good: taken")
    both("TLS with a plain server", "GET", ["https://localhost:%d/ok" % plain.port])
    far = "http://packages.example/ok"
    both("proxy", "GET", [far], {"http_proxy": "http://127.0.0.1:%d" % proxy.port}, "\\00hello \\00\\ff")
    say([x.replace(":80/", "/") for x in proxy.seen] == ["GET " + far] * 2, "net proxy: both asked it", repr(proxy.seen))
    both("proxy without http://", "GET", [far], {"http_proxy": "127.0.0.1:%d" % proxy.port}, "\\00hello \\00\\ff")
    both("proxy with a login", "GET", [far], {"http_proxy": "http://us%%20er:p:%%25%%26@127.0.0.1:%d/" % locked.port}, "\\00hello \\00\\ff")
    both("proxy with a wrong login", "GET", [far], {"http_proxy": "http://x:y@127.0.0.1:%d/" % locked.port})
    both("proxy that is not there", "GET", [far], {"http_proxy": "http://127.0.0.1:%d" % free_port()})
    both("proxy with an unknown name", "GET", [far], {"http_proxy": "http://no-such-host.invalid:80"})
    n = len(proxy.seen)
    both("no_proxy", "GET", [here + "/ok"], {"http_proxy": "http://127.0.0.1:%d" % proxy.port, "no_proxy": "example.org, .localhost"}, "\\00hello \\00\\ff")
    say(len(proxy.seen) == n, "net no_proxy: the proxy was not asked")
