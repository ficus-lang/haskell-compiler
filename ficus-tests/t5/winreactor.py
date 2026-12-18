#!/usr/bin/env python3
"""winreactor.py: part `reactor` of winsmoke.py (WIN-D4b-4, docs/notes/WIN-D4B.md): `ficus.exe reactor` under Wine, against the Haskell
compiler's reactor on Linux (reactorcmds.py's project, requests and comparison).

same     the requests of reactorcmds.py: status, the named headers and the body equal to Linux's, apart from the names that Windows reads
         otherwise (WINDOWS: 404 there, by the Windows rules of Develop.Rules); the index of the top folder by status (its list has those names)
windows  paths that only Windows has: device names (also with an extension, a superscript digit, CONIN$), streams (::$DATA), drives, `\\`,
         a dot or space at the end of a file or folder, <>|?*; names that look like those and are none are served; upper case finds the file
host     both loopback addresses answer; another Host is 421; --host=0.0.0.0 has no check
port     a port in use on 127.0.0.1 and on ::1: exit code 1 and the text that names --port=N+1, equal to Linux's
ctrlc    Ctrl+C on the console (wincon.exe): the exit code is STATUS_CONTROL_C_EXIT, no page child is left
A page is compiled in a child process (`__reactor-page`), so the pages of `same` show the child on Windows."""
import os, re, shutil, socket, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import reactorcmds

# reactorcmds' cases that Windows answers otherwise: its rules refuse these names (on Linux they are files that Elm serves)
WINDOWS = {"encoded backslash name", "stream name", "device name", "device name with an extension", "dot at the end", "space at the end", "control character"}
# (target, status): only on Windows
EXTRA = [
    ("/CON", 404), ("/aux.html", 404), ("/com1.txt", 404), ("/LPT9", 404), ("/COM%C2%B9", 404), ("/lpt%C2%B3.txt", 404), ("/conin$", 404),
    ("/CONOUT$.txt", 404), ("/clock$", 404), ("/nul/", 404), ("/NUL/README.md", 404), ("/con/", 404), ("/aux/", 404), ("/prn/", 404), ("/com1/", 404), ("/lpt1/", 404), ("/sub/nul", 404), ("/sub/NUL.elm", 404), ("/prn.tar.gz", 404),
    ("/notes.txt::$DATA", 404), ("/notes.txt%3A%3A%24DATA", 404), ("/notes.txt:x", 404), ("/c:notes.txt", 404), ("/C:%5CWindows%5Cwin.ini", 404),
    ("/notes.txt.", 404), ("/notes.txt%20", 404), ("/notes.txt...", 404), ("/sub./inner.txt", 404), ("/sub%20/inner.txt", 404),
    ("/sub%5Cinner.txt", 404), ("/%5C%5Cserver%5Cshare", 404), ("/a%3Cb", 404), ("/a%7Cb", 404), ("/a%2Ab", 404), ("/a%3Fb", 404), ("/a%22b", 404),
    ("/console.txt", 200), ("/com10.txt", 200), ("/nul-not.txt", 200), ("/conx", 200), ("/NOTES.TXT", 200), ("/Sub/Inner.txt", 200),
]
# pages of compile errors: they name files
REPORTS = {"page with errors", "page -dash.elm", "page --help.elm"}
MORE_FILES = [("console.txt", b"not a device\n"), ("com10.txt", b"not a device either\n"), ("nul-not.txt", b"nor this\n"), ("conx", b"x\n")]


class WinServer(reactorcmds.Server):
    """`wine ficus.exe reactor` in a copy of the project"""

    def __init__(self, wenv, exe, work, name, args, dos):
        self.dir = reactorcmds.write_project(os.path.join(work, name))
        for f, data in MORE_FILES: open(os.path.join(self.dir, f), "wb").write(data); os.utime(os.path.join(self.dir, f), (reactorcmds.MTIME, reactorcmds.MTIME))
        self.home = reactorcmds.e1smoke.fresh_home(os.path.join(work, "home-" + name))
        self.port = reactorcmds.free_port()
        self.outname = os.path.join(work, name + ".out")
        self.out, self.err = open(self.outname, "wb"), open(os.path.join(work, name + ".err"), "wb")
        env = dict(wenv, ELM_HOME=dos(self.home), https_proxy="http://127.0.0.1:9", http_proxy="http://127.0.0.1:9")
        self.p = subprocess.Popen(reactorcmds.CAP + ["900", "wine", exe, "reactor"] + [a.replace("PORT", str(self.port)) for a in args], cwd=self.dir, env=env, stdout=self.out, stderr=self.err)
        self.dos = dos(self.dir)
        deadline = time.time() + 180
        while time.time() < deadline and self.p.poll() is None:
            if b"Go to " in open(self.outname, "rb").read() and self.connects(): break
            time.sleep(0.1)


def view(server, answer, method):
    v = reactorcmds.view(server, answer, method)
    if isinstance(server, WinServer):
        body = v[2]
        for form in (server.dos, server.dos.replace("\\", "\\\\"), server.dos.replace("\\", "/")):
            body = body.replace(form.encode(), b"ROOT")
        v = (v[0], v[1], body)
    return v


def reactor(say, captured, dos, wenv, exe, ref, mingw, work, short):
    top = os.path.join(work, "reactor"); shutil.rmtree(top, ignore_errors=True); os.makedirs(top)
    open(os.path.join(top, "secret.txt"), "w").write("beside the project: never served\n")
    servers = []
    try:
        win = WinServer(wenv, exe, top, "win", ["--port=PORT"], dos); servers.append(win)
        lin = reactorcmds.Server(ref, top, "ref", ["--port=PORT"]); servers.append(lin)
        say(win.p.poll() is None and lin.p.poll() is None, "reactor: both servers listen, ficus.exe prints Go to http://localhost:%d" % win.port, open(win.outname, errors="replace").read() + open(os.path.join(top, "win.err"), errors="replace").read())
        for name, target, extra, method, status, want in reactorcmds.CASES:
            if short and not (name in WINDOWS or name.startswith("page") or name.startswith("dot dot") or name in ("index", "folder without /", "range 0-9", "304: same time", "asset elm.js", "drive", "NUL")): continue
            w = view(win, reactorcmds.request(win.port, target, extra, method), method)
            if name in WINDOWS:
                say(w[0] == 404, "reactor, same: %s (%s): 404 on Windows (%s)" % (name, target, w[0]))
                continue
            r = view(lin, reactorcmds.request(lin.port, target, extra, method), method)
            # Windows' own: a report names files with `\` and the project's folder by its Windows path, and its tables are as wide as those
            # paths: there the status and the titles of the reports are compared; the project's folder in a body makes Content-Length differ;
            # an index lists the files in the order of the folder (Elm's code does not sort them), which differs: there the lines are compared
            if name == "index":           # its list has the names that Windows reads otherwise, and MORE_FILES
                say(w[0] == r[0] == 200, "reactor, same: %s: status %s" % (name, w[0])); continue
            if name in REPORTS:
                w, r = [(x[0], x[1].get("content-type"), sorted(re.findall(rb'"title": ?"([^"]*)"', x[2]))) for x in (w, r)]
                say(bool(w == r and w[2]), "reactor, same: %s (%s): status and the titles of the reports equal (%s)" % (name, target, w[2]), repr((w, r)))
                continue
            if b"ROOT" in w[2]:
                w, r = [(x[0], {h: v for h, v in x[1].items() if h != "content-length"}, x[2]) for x in (w, r)]
            if name.startswith("index"):
                w, r = [(x[0], x[1], b"\n".join(sorted(x[2].split(b"\n")))) for x in (w, r)]
            say(w == r, "reactor, same: %s (%s %s): %s" % (name, method, target, "equal, %d" % r[0] if w == r else reactorcmds.diff_text(w, r)))
        for target, status in EXTRA if not short else [e for e in EXTRA if e[0] in ("/CON", "/com1.txt", "/COM%C2%B9", "/conin$", "/notes.txt::$DATA", "/notes.txt.", "/sub%5Cinner.txt", "/console.txt", "/NOTES.TXT")]:
            g = reactorcmds.request(win.port, target)
            say(g[0] == status, "reactor, windows: %s gives %d (%s)" % (target, status, g[0]), repr(g[2][:300]))

        # host
        for host, status in (("localhost:PORT", 200), ("[::1]:PORT", 200), ("evil.example", 421)):
            g = reactorcmds.request(win.port, "/notes.txt", host=host); say(g[0] == status, "reactor, host: Host %s gives %d (%s)" % (host, status, g[0]))
        g = reactorcmds.request(win.port, "/notes.txt", address="::1"); say(g[0] == 200 and g[2] == b"0123456789abcdefghijklmnopqrstuvwxyz\n", "reactor, host: localhost answers on ::1 too (%s)" % g[0])
        win.stop(); lin.stop()
        if not short:
            s = WinServer(wenv, exe, top, "all", ["--port=PORT", "--host=0.0.0.0"], dos); servers.append(s)
            g = reactorcmds.request(s.port, "/notes.txt", host="evil.example"); say(g[0] == 200, "reactor, host: --host=0.0.0.0 has no check (%s)" % g[0])
            s.stop()

        # port
        for where in ("127.0.0.1", "::1"):
            blocker = socket.socket(socket.AF_INET6 if ":" in where else socket.AF_INET); blocker.bind((where, 0)); blocker.listen(1); port = blocker.getsockname()[1]
            h = reactorcmds.e1smoke.fresh_home(os.path.join(top, "home-port")) if not os.path.isdir(os.path.join(top, "home-port")) else os.path.join(top, "home-port")
            w = captured(["wine", exe, "reactor", "--port=%d" % port], top, dict(wenv, ELM_HOME=dos(h)))
            r = captured([ref, "reactor", "--port=%d" % port], top, reactorcmds.env_for(h))
            blocker.close()
            say(w[0] == 1 and w == r and "--port=%d" % (port + 1) in w[2], "reactor, port: in use on %s: exit %d, the same text as Linux" % (where, w[0]), repr((w, r)))

        # Ctrl+C on the console
        c = os.path.join(top, "ctrlc"); os.makedirs(c)
        wincon = os.path.join(top, "wincon.exe")
        p = subprocess.run([mingw, "-O1", "-w", "-municode", os.path.join(HERE, "wincon.c"), "-static", "-o", wincon], capture_output=True, text=True)
        reactorcmds.write_project(os.path.join(c, "p"))
        open(os.path.join(c, "script.txt"), "w").write("wait 1 Go to\nsleep 500\nctrlc\n")
        h = os.path.join(top, "home-win")
        g = captured(["wine", wincon, "850", dos(os.path.join(c, "out.txt")), dos(os.path.join(c, "err.txt")), dos(os.path.join(c, "script.txt")), exe, "reactor", "--port=%d" % reactorcmds.free_port()], os.path.join(c, "p"), dict(wenv, ELM_HOME=dos(h)))
        said = g[1].split()
        say(p.returncode == 0 and said == ["C000013A"], "reactor, ctrlc: Ctrl+C on its console ends it (%s)" % said, repr(g) + p.stderr)
    finally:
        for s in servers: s.stop()
