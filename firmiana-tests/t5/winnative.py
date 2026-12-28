"""winnative.py (WIN-D3): the group `native` of winsmoke.py: fmn.exe builds, runs and tests native programs under Wine.

The C compiler beside fmn.exe is the llvm-mingw that runs on Windows (--winhost DIR; default tools/win-host beside the worktree). Where
it matters which compiler is started, and where there is none for Windows, it is winstand.c: a Windows program that writes down that
it was called and hands its command to the llvm-mingw for Linux (Standin below).

Expected: what the Linux compiler's program says, what `fmn run` and `fmn test` of it do, or written here."""
import json, os, re, secrets, shutil, socketserver, struct, subprocess, sys, threading

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
CLANG = "x86_64-w64-mingw32-clang"
PARTS = ["order", "batch", "run", "long", "test", "ffi", "ctrlc"]

ECHO = """module Echo exposing (main)

import Cli
import Console
import Io
import Task exposing (Task)


main : Cli.Program
main =
    Cli.program Io.errorToString
        (Cli.arguments
            |> Task.andThen (\\args -> Console.printLine (String.join "|" args))
            |> Task.andThen (\\_ -> loop 0)
        )


loop : Int -> Task Io.Error Int
loop n =
    Console.readLine
        |> Task.andThen
            (\\line ->
                case line of
                    Just l ->
                        Console.printLine (l ++ " " ++ String.fromInt (String.length l)) |> Task.andThen (\\_ -> loop (n + 1))

                    Nothing ->
                        Console.eprintLine "the end" |> Task.map (\\_ -> 40 + n)
            )
"""
SHIM_MAIN = """module Shim exposing (main)

import Cli
import Console
import Io
import Task


extern "shim_scale" scale : Int -> Int
extern "shim_greet" greet : String -> String
extern "shim_end" end : Int -> Int


main : Cli.Program
main =
    Cli.program Io.errorToString
        (Console.printLine (greet "\u03bb" ++ String.fromInt (scale 21))
            |> Task.andThen (\\_ -> Console.flush)
            |> Task.andThen (\\_ -> Cli.arguments)
            |> Task.map (\\args -> end (List.length args))
        )
"""
SHIM_C = """#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "fmn_ffi.h"
#include "greeting.h"
#ifdef _WIN32
#include <windows.h>
#endif
int64_t shim_scale(int64_t x) { return SHIM_FACTOR * x; }
fmn_str shim_greet(const char *p, size_t n) { char b[64]; int k = snprintf(b, sizeof b, GREETING "%.*s ", (int)n, p); return fmn_ffi_string(b, (size_t)k); }
/* 1 argument: a crash; 2: wait for Ctrl+C */
int64_t shim_end(int64_t n) {
#ifdef _WIN32
  if (n == 1) TerminateProcess(GetCurrentProcess(), 0xC0000005);      /* the code of a crash, without the debugger of Wine or a report of Windows */
  if (n == 2) { fclose(fopen("ready", "w")); Sleep(30000); }
#endif
  return n;
}
"""
BROKEN = "module Broken exposing (main)\n\nimport Cli\n\n\nmain : Cli.Program\nmain =\n    1 + \"\"\n"


class Standin(socketserver.ThreadingTCPServer):
    """runs the tools that winstand.exe is asked for; `seen`: (path of the stand-in, its first argument)"""
    allow_reuse_address = daemon_threads = True

    def __init__(self, mingw, prefix):
        super().__init__(("127.0.0.1", 0), Asked)
        self.bin, self.prefix, self.token, self.seen = os.path.dirname(os.path.abspath(mingw)), prefix, secrets.token_hex(16), []
        threading.Thread(target=self.serve_forever, daemon=True).start()
        self.env = "%d:%s" % (self.server_address[1], self.token)

    def unix(self, text):
        """an argument with a Windows path in it, as Linux has it"""
        if "\\" not in text and not re.match(r"(-I|-L)?[A-Za-z]:", text): return text
        m = re.match(r"(-I|-L|)([A-Za-z]):(.*)$", text, re.S)
        if not m: return text if text.startswith("-D") else text.replace("\\", "/")
        rest = m.group(3).replace("\\", "/")
        return m.group(1) + (rest if m.group(2).upper() == "Z" else os.path.join(self.prefix, "drive_" + m.group(2).lower(), rest.lstrip("/")))


class Asked(socketserver.StreamRequestHandler):
    def text(self):
        b = bytearray()
        while True:
            c = self.rfile.read(1)
            if c in (b"", b"\0"): return b.decode()
            b += c

    def handle(self):
        if self.text() != self.server.token: return
        me, here = self.text(), self.text()
        args = [self.text() for _ in range(int(self.text()))]
        data = self.rfile.read(int(self.text()))
        self.server.seen.append((me, args[0] if args else ""))
        tool = {"clang": CLANG, "gcc": CLANG}.get(re.sub(r"\.exe$", "", me.replace("\\", "/").split("/")[-1], flags=re.I).lower())
        tool = tool or ("x86_64-w64-mingw32-windres" if "windres" in me else CLANG)
        p = subprocess.run(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "600", os.path.join(self.server.bin, tool)]
                           + [self.server.unix(x) for x in args], cwd=self.server.unix(here), input=data, capture_output=True)
        self.wfile.write(struct.pack("<I", p.returncode & 0xffffffff) + struct.pack("<I", len(p.stdout)) + p.stdout + struct.pack("<I", len(p.stderr)) + p.stderr)


def write_project(d, files, firmiana=None):
    for f, s in files.items(): os.makedirs(os.path.dirname(os.path.join(d, f)), exist_ok=True); open(os.path.join(d, f), "w").write(s)
    j = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}}, "test-dependencies": {"direct": {}, "indirect": {}}}
    if firmiana: j["firmiana"] = firmiana
    json.dump(j, open(os.path.join(d, "elm.json"), "w")); return d


def shim_project(d):
    return write_project(d, {"src/Shim.fmn": SHIM_MAIN, "c/shim.c": SHIM_C, "c/inc 1/greeting.h": '#define GREETING "hi "\n', "runtime/fmn_ffi.h": open(os.path.join(ROOT, "runtime", "fmn_ffi.h")).read()},
                         {"c-ffi": {"sources": ["c/shim.c"], "include-dirs": ["c/inc 1", "runtime"], "cflags": ["-DSHIM_FACTOR=2"]}})


def native(say, captured, dos, wenv, exe, ref, mingw, home_src, work, short=False, winhost=None, parts=None):
    sys.path.insert(0, os.path.join(ROOT, "firmiana-tests", "test1"))
    import run as test1
    parts = parts or ([p for p in PARTS if p != "long"] if short else PARTS)
    top = os.path.join(work, "native"); shutil.rmtree(top, ignore_errors=True)
    dist = os.path.join(top, "dist 1"); beside = os.path.join(dist, "share", "firmiana", "llvm-mingw"); os.makedirs(os.path.join(dist, "bin")); os.makedirs(os.path.join(beside, "bin"))
    firmiana = os.path.join(dist, "bin", "fmn.exe"); shutil.copy(exe, firmiana)
    stand = os.path.join(top, "winstand.exe")
    p = subprocess.run([mingw, "-O1", "-w", "-municode", os.path.join(HERE, "winstand.c"), "-o", stand, "-static", "-lws2_32"], capture_output=True, text=True)
    if p.returncode: say(False, "native: the stand-in is built", p.stderr); return
    server = Standin(mingw, wenv["WINEPREFIX"])
    for f in (CLANG, "llvm-windres"): shutil.copy(stand, os.path.join(beside, "bin", f + ".exe"))
    real = os.path.join(top, "real"); shutil.move(beside, real)
    if winhost: os.symlink(os.path.abspath(winhost), beside)
    else: shutil.copytree(real, beside)
    tmp = os.path.join(top, "tmp"); os.makedirs(tmp)
    homes = {"win": home_src(os.path.join(work, "native-home-win")), "ref": home_src(os.path.join(work, "native-home-ref"))}
    base = {"FIRMIANA_STANDIN": server.env, "ELM_HOME": dos(homes["win"])}

    def win(args, cwd, more={}, stdin=b"", prog=None):
        env = dict(wenv, **base); env.pop("CC", None); env.pop("FIRMIANA_CC", None); env.update(more)
        return captured(["wine", prog or firmiana] + args, cwd, env, stdin)
    def linux(args, cwd, stdin=b""):
        env = dict(os.environ, ELM_HOME=homes["ref"], CC="gcc")
        for k in ("FIRMIANA_HOME", "FIRMIANA_CC"): env.pop(k, None)
        return captured([ref] + args, cwd, env, stdin)
    def project(name, files): return write_project(os.path.join(top, name), files)
    def show(*got): return "\n".join("exit %d\n%s%s" % (g[0], g[1][-900:], g[2][-900:]) for g in got)
    def callers(args, cwd, more): server.seen.clear(); g = win(args, cwd, more); return g, sorted({me for me, _ in server.seen})
    files = {"src/Echo.fmn": ECHO, "src/Broken.fmn": BROKEN}
    lines, words = "a b\r\nλ é\r\nlast".encode(), ["one", "two words", 'a"b\\', "naïve λ", ""]

    if "order" in parts:
        # the names of the output, all the same program
        d, l = project("names", files), project("names-linux", files)
        want = linux(["make", "src/Echo.fmn", "--output=app"], l); want = captured([os.path.join(l, "app")] + words, l, dict(os.environ), lines.replace(b"\r", b""))
        ways = [["--output=app"], ["--output=app.exe"], ["--output=app", "--target=win64"], ["--output=app.exe", "--target=native"], []]
        for w in ways[:1] if short else ways:
            name = "app.exe" if w else "Echo.exe"
            g = win(["make", "src/Echo.fmn"] + w, d); there = sorted(f for f in os.listdir(d) if f.lower().startswith(("app", "echo")))
            r = win(words, d, {}, lines, os.path.join(d, name)) if there == [name] else (None, "", "")
            say(g[0] == 0 and there == [name] and r == want, "native: make %s writes %s, which says what Linux's says" % (" ".join(w) or "without --output", name), show(g, want) + "\n%r %r" % (there, r))
            for f in there: os.remove(os.path.join(d, f))
        # which compiler: each in a folder of its own, all there; then one after the other is taken away
        places = {k: os.path.join(top, "cc " + k) for k in ("flag", "firmiana_cc", "cc", "path")}
        for k, p in places.items(): shutil.copytree(os.path.join(real, "bin"), p)
        d = project("order", files); false = [CLANG, "clang", "gcc", "cc"]
        for f in false: shutil.copy(stand, os.path.join(d, f + ".exe"))
        shutil.copytree(os.path.join(real, "bin"), os.path.join(d, "bin"))
        at = lambda k, f=CLANG + ".exe": dos(os.path.join(places[k], f))
        system = "C:\\windows\\system32"
        env = {"FIRMIANA_CC": at("firmiana_cc", CLANG), "CC": at("cc"), "WINEPATH": ""}      # a path with a space, with and without .exe
        wpath = {"WINEPATH": ".;;bin;" + dos(places["path"])}
        make = ["make", "src/Broken.fmn", "--output=app"]
        def expect(name, args, more, who, title="TYPE MISMATCH", gate=False):
            if short and not gate: return
            g, seen = callers(args, d, more); folder = None if who is None else dos(who)
            ok = g[0] != 0 and title in g[2] and (seen == [] if who is None else len(seen) == 1 and seen[0].lower().startswith(folder.lower() + "\\"))
            say(ok, "native: " + name, show(g) + "\nstarted: %s" % seen); return g
        expect("--cc goes first", make + ["--cc=" + at("flag")], dict(env, **wpath), places["flag"])
        expect("then FIRMIANA_CC", make, dict(env, **wpath), places["firmiana_cc"])
        expect("then CC, in quotes, with an argument", make, dict(wpath, CC='"%s" -DX' % at("cc")), places["cc"])
        expect("then llvm-mingw beside fmn.exe", make, wpath, None if winhost else os.path.join(beside, "bin"))      # winhost: not a stand-in
        expect("a name is looked up in PATH", make + ["--cc=clang"], dict(wpath, WINEPATH=dos(os.path.join(top, "only clang")) if os.makedirs(os.path.join(top, "only clang"), exist_ok=True) or shutil.copy(stand, os.path.join(top, "only clang", "clang.exe")) else ""), os.path.join(top, "only clang"))
        shutil.rmtree(beside) if not winhost else os.remove(beside)
        expect("then PATH, and not the folder of the project", make, wpath, places["path"], gate=True)
        g = expect("no compiler: the false ones of the project are not started", make, {"WINEPATH": ".;;bin"}, None, "NO C COMPILER", gate=True)
        text = g[2]
        say("llvm-mingw-20261202-ucrt-x86_64.zip" in text and dos(os.path.join(beside, "bin", CLANG + ".exe")) in text and "releases/tag/20261202" in text, "native: the message says what to get and where to put it", text)
        os.makedirs(beside); expect("an empty llvm-mingw beside fmn.exe is said", make, wpath, None, "has no bin\\", gate=True)
        os.rmdir(beside)
        expect("--cc=clang with only a false one", make + ["--cc=clang"], {"WINEPATH": ".;bin"}, None, "cannot be found", gate=True)
        if winhost: os.symlink(os.path.abspath(winhost), beside)
        else: shutil.copytree(real, beside)

    if "batch" in parts:
        bat = os.path.join(top, "bat files", "cc λ.bat"); os.makedirs(os.path.dirname(bat))
        open(bat, "w", newline="").write('@echo off\r\nchcp 65001 >nul\r\n"%s" %%*\r\n' % dos(os.path.join(real, "bin", CLANG + ".exe")))
        if not short:
            d = project("batch (1) λ", files); g = win(["make", "src/Echo.fmn", "--output=app", "--cc=" + dos(bat)], d)
            r = win(words, d, {}, lines, os.path.join(d, "app.exe")) if g[0] == 0 else (None,)
            say(g[0] == 0 and r[0] == 43, "native: a .bat as the compiler, in a folder with a space", show(g) + repr(r))
        d = project("R&D ^1", files); g = win(["make", "src/Echo.fmn", "--output=app", "--cc=" + dos(bat)], d)
        say(g[0] != 0 and "BATCH FILE AS THE C COMPILER" in g[2] and not os.path.exists(os.path.join(d, "app.exe")), "native: a .bat and a folder with & in its name: the message", show(g))
        if not short:
            g = win(["make", "src/Echo.fmn", "--output=app"], d); say(g[0] == 0 and os.path.exists(os.path.join(d, "app.exe")), "native: the same folder with the .exe", show(g))
            d = project("100% λ", files); g = win(["make", "src/Echo.fmn", "--output=app"], d); say(g[0] != 0 and "use a folder without %" in " ".join(g[2].split()), "native: a folder with % in its name, where clang cannot write: the message", show(g))

    deep = os.path.join(*["deep " + "y" * 60] * 4)
    def left(): return [os.path.join(w, f) for w, _, fs in os.walk(os.path.join(wenv["WINEPREFIX"], "drive_c", "users")) for f in fs if f.startswith(("firmiana-run", "firmiana-check"))]
    for f in left(): os.remove(f)                                # of an earlier run that was stopped, in the same --work
    for part, name in (("run", "naïve λ folder"), ("long", deep)):
        if part not in parts: continue
        d, l = project(name if part == "run" else "long", files), project("run-linux-" + part, files)
        if part == "long":                         # the folder itself is short (Windows), the module's path is not
            for q in (d, l): os.makedirs(os.path.join(q, deep)); shutil.move(os.path.join(q, "src", "Echo.fmn"), os.path.join(q, deep, "Echo.fmn")); j = json.load(open(os.path.join(q, "elm.json"))); j["source-directories"] = ["src", deep]; json.dump(j, open(os.path.join(q, "elm.json"), "w"))
        main = "src/Echo.fmn" if part == "run" else deep + "/Echo.fmn"
        args = ["run", main, "--"] + words
        g, w = win(args, d, {}, lines), linux(args, l, lines.replace(b"\r", b""))
        say(g[:2] == w[:2] and g[0] == 43 and g[2].endswith("the end\n"), "native: fmn run, %s: arguments, stdin, stdout and exit code as on Linux" % ("a folder with a space and letters" if part == "run" else "a module in a path of over 260 characters"), show(g, w))
        say(not left() and not [f for f in os.listdir(os.path.join(d, "elm-stuff", "firmiana-native")) if f.endswith(".c")], "native: fmn run leaves no program behind", repr(left()))
        if part == "long":
            out = deep.replace("/", "\\") + "\\" + "z" * 40 + "\\app"; g = win(["make", main, "--output=" + out], d)
            say(g[0] == 0 and os.path.exists(os.path.join(d, deep, "z" * 40, "app.exe")), "native: a program in a path of over 260 characters", show(g))
            root = os.path.join(top, "root"); root = os.path.join(root, "z" * 100, "z" * (236 - len(dos(root)) - 102)); write_project(root, files)
            g = win(["run", "src/Echo.fmn", "--"] + words, root, {}, lines)
            say(g[:2] == w[:2], "native: fmn run in a folder of 236 characters: the C file has more than 260", show(g))
        else:
            # CHECK-FALLBACK: fmn.exe starts itself again without the pass that a planted fault is in: the arguments, stdin and the exit code go through two programs
            line = "Firmiana: an internal check refused an optimisation: "
            f = {"FIRMIANA_RC_MUTATE": "0", "FMN_STRICT_CHECKS": ""}
            g = win(args, d, f, lines); say(g[:2] == w[:2] and g[2].count(line) == 1 and g[2].endswith("the end\n"), "native: fmn run after a refusal of an internal checker: as on Linux, and the line", show(g, w))
            g = win(["make", main, "--output=x.c"], d, dict(f, FMN_STRICT_CHECKS="1")); say(g[0] == 1 and "rc check:" in g[2] and line not in g[2], "native: the same with FMN_STRICT_CHECKS=1: refused", show(g))
            say(not left(), "native: a refusal leaves no file behind", repr(left()))
            if short: continue
            g = win(["run", "src/Broken.fmn"], d); say(g[0] == 1 and g[1] == "" and "TYPE MISMATCH" in g[2], "native: fmn run of a program that does not compile", show(g))

    if "test" in parts:
        src = os.path.join(ROOT, "firmiana-tests", "test1"); d = os.path.join(top, "tests λ 1"); shutil.copytree(os.path.join(src, "project"), d)
        g = win(["test"] + test1.RUN, d); report, stream = test1.split(g[1])
        say(g[0] == 2 and report == open(os.path.join(src, "expected", "report.out")).read() and stream == open(os.path.join(src, "expected", "stream.out")).read(), "native: fmn test: the report, the values and exit code 2", show(g))
        if not short:
            g = win(["test", "tests\\SmokeTests.elm", "--fuzz=5"], d); say(g[0] in (0, 2, 3) and "Running " in g[1], "native: fmn test of one file, a seed of its own", show(g))
            shutil.rmtree(os.path.join(d, "tests")); os.makedirs(os.path.join(d, "tests")); open(os.path.join(d, "tests", "CrashTests.elm"), "w").write(test1.CRASH)
            g = win(["test"], d); say(g[0] == 1 and "stopped before its summary" in g[2], "native: fmn test: a crash in a test", show(g))

        # FFI-test: the project under test has "c-ffi" with relative paths in "include-dirs", "cflags" ("-Iextra") and "ldflags" ("-Llib" and a
        # library of the project); fmn.exe builds the test program in elm-stuff/firmiana-test, so they must mean the folder of the project
        sys.path.insert(0, os.path.join(ROOT, "firmiana-tests", "test1")); import cffi
        include = os.path.join(dist, "share", "firmiana", "include"); os.makedirs(include, exist_ok=True); shutil.copy(cffi.HEADER, include)
        d = cffi.project(top, "c-ffi tests λ 1", True, cc=(mingw,), ar=os.path.join(os.path.dirname(os.path.abspath(mingw)), "llvm-ar"))
        g = win(["test"], d); say(g[0] == 0 and "TEST RUN PASSED" in g[1], "native: fmn test of a project with c-ffi: relative include-dirs, cflags and ldflags", show(g))
        g = win(["test"], os.path.join(d, "tests")); say(g[0] == 0 and "TEST RUN PASSED" in g[1], "native: fmn test of a project with c-ffi, started in tests\\", show(g))

    if "ffi" in parts or "ctrlc" in parts:
        d = os.path.join(top, "shim λ 1"); shim_project(d)
        g = win(["run", "src/Shim.fmn"], d); say(g[:2] == (0, "hi λ 42\n"), "native: a c-ffi shim, with an include folder and a flag", show(g))
        if not short:                              # in the short form Ctrl+C shows a code of 32 bits
            # all 32 bits of the exit code: cmd.exe shows them
            open(os.path.join(d, "code.bat"), "w", newline="").write('@"%s" run src/Shim.fmn -- crash\r\n@echo code %%errorlevel%%\r\n' % dos(firmiana))
            g = win(["/c", "code.bat"], d, prog="cmd"); say("code -1073741819" in g[1], "native: fmn run gives the code of a crash", show(g))
    if "ctrlc" in parts:
        ctrlc = os.path.join(top, "ctrlc.exe"); shutil.copy(stand, ctrlc)
        g = win(["60", dos(firmiana), "run", "src/Shim.fmn", "--", "wait", "here"], d, prog=ctrlc)
        say(g[1].strip() == "C000013A" and os.path.exists(os.path.join(d, "ready")) and not left(), "native: Ctrl+C ends the program of fmn run, then fmn with its code, and nothing is left", show(g) + repr(left()))
    server.shutdown()
