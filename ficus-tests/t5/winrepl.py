#!/usr/bin/env python3
"""winrepl.py: part `repl` of winsmoke.py (WIN-D4b-4, docs/notes/WIN-D4B.md): `ficus.exe repl` under Wine.

node   Wine has no node.exe: winstand.exe by the name node.exe stands in for it (its input, the program, goes to Linux's node, which this
       file runs; when the stand-in ends first, after Ctrl+C, that node is killed). It is found through PATH, as ficus.exe looks: a node.exe
       in the current folder alone is not taken (Haskell's findExecutable would: SearchPath looks there first); --interpreter with a whole path
pipe   scripts of replcmds.py on a pipe: exit code, stdout and stderr equal to the Haskell compiler's on Linux, byte for byte
console wincon.exe, a console typed at: code page 850 and letters that are not ASCII, Backspace, Ctrl+C at the prompt, in a multi-line input and
       in a running evaluation (<cancelled>, the session and its state go on), Ctrl+Z and Enter as the end (exit code 0)

Wine's console is not Windows' (conhost): what it shows about the console's line editing and Ctrl+C is a first check; the kit does it on Windows."""
import os, re, shutil, socket, socketserver, struct, subprocess, sys, threading

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import e1smoke
import replcmds

SHORT = ["expressions", "definitions", "multi-line", "type error", "runtime crash", "unicode", "carriage returns", "no newline at the end", "help", "interpreter missing"]

# (name, code page, script for wincon (\\r Enter, \\b Backspace, \\z Ctrl+Z, \\c the key Ctrl+C), texts that OUT must have in this order, exit code).
# AFTER_CTRLC: Wine's console gives the line after a read that Ctrl+C ended to that read, which is gone: an empty line is typed first there
# (WINE: what is typed only under Wine; the kit types the same without it).
CONSOLE = [
    ("code page 850, letters that are not ASCII, Backspace", "850",
     ['type "h\u00e9llo \u03bb \u00fc"\\r', 'wait 1 : String', 'type 1 + 22\\b\\r', 'wait 1 3 : number', 'type \\z\\r'],
     ['"h\u00e9llo \u03bb \u00fc" : String', "3 : number"], 0),
    ("Ctrl+C at the prompt drops what was typed", "1252",
     ["type 1 + 1\\r", "wait 1 2 : number", "type 40 +", "sleep 500", "type \\c", "wait 3 > ", "WINE type \\r", "type 7\\r", "wait 1 7 : number", "type \\z\\r"],
     ["2 : number", "> \n> ", "7 : number"], 0),
    ("Ctrl+C in a multi-line input drops it", "65001",
     ["type (1 +\\r", "wait 1 | ", "type \\c", "wait 2 > ", "WINE type \\r", "type 8\\r", "wait 1 8 : number", "type \\z\\r"],
     ["| \n> ", "8 : number"], 0),
    ("Ctrl+C in a running evaluation: <cancelled>, the session and its definitions go on", "850",
     ["type x = 5\\r", "wait 1 5 : number", "type loop n = if n < 0 then n else loop (n + 1)\\r", "wait 1 <function>", "type loop 0\\r", "file MARK", "sleep 300", "ctrlc",
      "wait 1 <cancelled>", "type x + 1\\r", "wait 1 6 : number", "type \\z\\r"],
     ["5 : number", "<cancelled>", "6 : number"], 0),
    ("Ctrl+Z and Enter at once end it", "850", ["wait 1 > ", "type \\z\\r"], ["> "], 0),
]


class Node(socketserver.ThreadingTCPServer):
    """the server of winstand.exe by the name node.exe: Linux's node with the program that came; `started` counts them, MARK is there while one runs"""
    allow_reuse_address = daemon_threads = True

    def __init__(self, mark):
        import secrets
        super().__init__(("127.0.0.1", 0), Asked)
        self.token, self.mark, self.started, self.node = secrets.token_hex(16), mark, 0, shutil.which("node")
        threading.Thread(target=self.serve_forever, daemon=True).start()
        self.env = "%d:%s" % (self.server_address[1], self.token)


class Asked(socketserver.StreamRequestHandler):
    def text(self):
        b = bytearray()
        while True:
            c = self.rfile.read(1)
            if c in (b"", b"\0"): return b.decode()
            b += c

    def handle(self):
        if self.text() != self.server.token: return
        self.text(); self.text()
        args = [self.text() for _ in range(int(self.text()))]
        data = self.rfile.read(int(self.text()))
        self.server.started += 1
        p = subprocess.Popen(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "300", self.server.node] + args,
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        open(self.server.mark, "w").close()
        gone = threading.Event()

        def watch():
            try:
                self.request.recv(1)              # the stand-in sends nothing more: an end here is its end
            except OSError:
                pass
            gone.set()
            if p.poll() is None: p.kill()
        threading.Thread(target=watch, daemon=True).start()
        out, err = p.communicate(data)
        if os.path.exists(self.server.mark): os.remove(self.server.mark)
        if not gone.is_set():
            try: self.wfile.write(struct.pack("<I", p.returncode & 0xffffffff) + struct.pack("<I", len(out)) + out + struct.pack("<I", len(err)) + err)
            except OSError: pass


def repl(say, captured, dos, wenv, exe, ref, mingw, fresh_home, work, short):
    top = os.path.join(work, "repl"); shutil.rmtree(top, ignore_errors=True); os.makedirs(top)
    nodebin = os.path.join(top, "node bin"); os.makedirs(nodebin)
    for src, out, more in (("winstand.c", os.path.join(nodebin, "node.exe"), ["-lws2_32"]), ("wincon.c", os.path.join(top, "wincon.exe"), [])):
        p = subprocess.run([mingw, "-O1", "-w", "-municode", os.path.join(HERE, src), "-static", "-o", out] + more, capture_output=True, text=True)
        if p.returncode: say(False, "repl: building %s" % src, p.stderr); return
    mark = os.path.join(top, "node-running")
    node = Node(mark)
    homes = {k: fresh_home(os.path.join(top, "home-" + k)) for k in ("win", "ref")}
    env = {"win": dict(wenv, ELM_HOME=dos(homes["win"]), FICUS_STANDIN=node.env, WINEPATH=dos(nodebin)), "ref": dict(replcmds_env(homes["ref"]))}

    def run(k, args, stdin, cwd, more={}):
        cmd = ["wine", exe] if k == "win" else [ref]
        return captured(cmd + ["repl"] + args, cwd, dict(env[k], **more), stdin)

    # node: through PATH; not from the current folder; a whole path
    d = os.path.join(top, "cwd"); os.makedirs(d)
    got = {k: run(k, [], b"1 + 2\n", d) for k in ("win", "ref")}
    say(got["win"] == got["ref"] and "3" in got["win"][1] and node.started == 1, "repl: node.exe found through PATH, the output equal (%d started)" % node.started, repr(got))
    shutil.copy(os.path.join(nodebin, "node.exe"), d)
    before = node.started
    win = run("win", [], b"1 + 2\n", d, {"WINEPATH": ""})
    # Linux without node in PATH (systemd-run and timeout by their whole paths: /usr/bin has node too)
    no_node = ":".join(x for x in env["ref"]["PATH"].split(":") if not any(os.path.exists(os.path.join(x, n)) for n in ("node", "nodejs")))
    p = subprocess.run([shutil.which("systemd-run"), "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", shutil.which("timeout"), "300", ref, "repl"],
                       cwd=d, env=dict(env["ref"], PATH=no_node), input=b"1 + 2\n", capture_output=True)
    ref_ = (p.returncode, p.stdout.decode(errors="replace"), p.stderr.decode(errors="replace"))
    say(win[0] == ref_[0] == 1 and win[2] == ref_[2] and node.started == before, "repl: a node.exe in the current folder only is not taken (exit %d, the same report)" % win[0], repr((win, ref_)))
    win = run("win", ["--interpreter", dos(os.path.join(nodebin, "node.exe"))], b"1 + 2\n", d, {"WINEPATH": ""})
    say(win == got["ref"] and node.started == before + 1, "repl: --interpreter with a whole path", repr(win))

    # pipe
    for name, stdin, args in replcmds.CASES:
        if short and name not in SHORT: continue
        g = {k: run(k, args, stdin.encode(), os.path.join(top, "cwd")) for k in ("win", "ref")}
        say(g["win"] == g["ref"], "repl, pipe: %s: exit %d, output equal" % (name, g["ref"][0]), "win %r\nref %r" % (g["win"], g["ref"]))

    # console
    for name, cp, steps, want, code in CONSOLE:
        if short and "running" not in name and "850" not in name: continue
        c = os.path.join(top, "console"); shutil.rmtree(c, ignore_errors=True); os.makedirs(c)
        open(os.path.join(c, "script.txt"), "w", encoding="utf-8").write("\n".join(s.replace("MARK", dos(mark)).replace("WINE ", "") for s in steps) + "\n")
        g = captured(["wine", os.path.join(top, "wincon.exe"), cp, "out.txt", "err.txt", "script.txt", exe, "repl", "--no-colors"], c, dict(env["win"]), b"")
        out = open(os.path.join(c, "out.txt"), "rb").read().decode(errors="replace") if os.path.exists(os.path.join(c, "out.txt")) else ""
        err = open(os.path.join(c, "err.txt"), "rb").read().decode(errors="replace") if os.path.exists(os.path.join(c, "err.txt")) else ""
        at, ok = 0, True
        for w in want:
            i = out.find(w, at)
            if i < 0: ok = False; break
            at = i + len(w)
        said = g[1].split()
        say(ok and said[:1] == ["%08X" % code] and len(said) == 1 and not os.path.exists(mark), "repl, console: %s (exit %s)" % (name, said[:1]), "%r\nOUT %r\nERR %r" % (g, out, err))
        shutil.copy(os.path.join(c, "out.txt"), os.path.join(top, "console-%d.txt" % CONSOLE.index((name, cp, steps, want, code))))
    node.shutdown()


def replcmds_env(home):
    return e1smoke.env_for(home)
