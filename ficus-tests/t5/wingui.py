#!/usr/bin/env python3
"""wingui.py: WIN-D4c, `ficus gui` and `make --output=NAME.gui` of ficus.exe under Wine (winsmoke.py --only gui calls it).
A fake GUI host for Windows (gui-host.exe, written here in C) prints its arguments as [..] lines like the shell script of pkgcmds.py (HOST), so the
output of `ficus.exe gui run ..` is compared with the Haskell compiler's on Linux. Then what has no Linux twin: the exit code of a crash, standard input,
Ctrl+C, a missing host, and `make --output=NAME.gui` without --target, which means --target=win64 there. `real`: the host's files of ../gui-host-w4/dist,
read only, as far as they go under Wine."""
import os, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
import pkgcmds

HOST_C = r"""
#include <windows.h>
#include <io.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
/* the arguments as UTF-8 lines [..]; FAKE_EXIT: the exit code (all 32 bits), FAKE_CRASH: the code of a crash, FAKE_STDIN: one line of the input, FAKE_WAIT: ready, then 30 s */
static void say(HANDLE h, const wchar_t *w) {
  char b[8192]; DWORD n;
  int k = WideCharToMultiByte(CP_UTF8, 0, w, -1, b, sizeof b, NULL, NULL);
  if (k > 1) WriteFile(h, b, (DWORD)(k - 1), &n, NULL);
}
int wmain(int argc, wchar_t **argv) {
  HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE), err = GetStdHandle(STD_ERROR_HANDLE);
  wchar_t v[64]; int i; DWORD n;
  for (i = 1; i < argc; i++) { say(out, L"["); say(out, argv[i]); say(out, L"]\n"); }
  say(err, L"to-stderr\n");
  if (GetEnvironmentVariableW(L"FAKE_STDIN", v, 64)) {
    char c, b[512]; int m = 0; DWORD got;
    while (m < 500 && ReadFile(GetStdHandle(STD_INPUT_HANDLE), &c, 1, &got, NULL) && got == 1 && c != '\n') b[m++] = c;
    WriteFile(out, "stdin:", 6, &n, NULL); WriteFile(out, b, (DWORD)m, &n, NULL); WriteFile(out, "\n", 1, &n, NULL);
  }
  if (GetEnvironmentVariableW(L"FAKE_WAIT", v, 64)) { fclose(fopen("ready", "w")); Sleep(30000); }
  if (GetEnvironmentVariableW(L"FAKE_CRASH", v, 64)) TerminateProcess(GetCurrentProcess(), 0xC0000005);
  if (GetEnvironmentVariableW(L"FAKE_EXIT", v, 64)) return (int)wcstoul(v, NULL, 10);
  return 0;
}
"""


def norm(text, top):
    return text.replace("\r\n", "\n").replace(top, "TOP").replace(top.replace("/", "\\"), "TOP").replace("Z:TOP", "TOP")


def gui(say, captured, dos, wenv, exe, ref, mingw, work, home_src, winhost=None, short=False, real=None):
    top = os.path.join(work, "gui"); shutil.rmtree(top, ignore_errors=True); os.makedirs(top)
    open(os.path.join(top, "host.c"), "w").write(HOST_C)
    p = subprocess.run([mingw, "-O1", "-w", "-municode", "host.c", "-o", "host.exe", "-static"], cwd=top, capture_output=True, text=True)
    if p.returncode: say(False, "gui: the fake host is built", p.stderr); return
    stand = os.path.join(top, "winstand.exe")
    p = subprocess.run([mingw, "-O1", "-w", "-municode", os.path.join(HERE, "winstand.c"), "-o", stand, "-static", "-lws2_32"], capture_output=True, text=True)
    if p.returncode: say(False, "gui: the stand-in is built", p.stderr); return
    page = "module Main exposing (main)\n\nimport Html\n\n\nmain =\n    Html.text \"\"\n"
    tops = {}
    for k, name in (("win", "dist w"), ("ref", "dist r")):
        t = tops[k] = os.path.join(top, name); share = os.path.join(t, "share", "ficus"); os.makedirs(os.path.join(t, "bin")); os.makedirs(share); os.makedirs(os.path.join(t, "p", "src"))
        shutil.copy(exe if k == "win" else ref, os.path.join(t, "bin", "ficus.exe" if k == "win" else "ficus"))
        if k == "win": shutil.copy(os.path.join(top, "host.exe"), os.path.join(share, "gui-host.exe"))
        else:
            open(os.path.join(share, "gui-host"), "w").write(pkgcmds.HOST); os.chmod(os.path.join(share, "gui-host"), 0o755)
        open(os.path.join(share, "gui-host-services.txt"), "w").write("dialog.open\nfile.read\nfile.write\n")
        open(os.path.join(t, "p", "src", "Main.elm"), "w").write(page)
        open(os.path.join(t, "p", "p.html"), "w").write("<p>x</p>")
        open(os.path.join(t, "p", "my page.html"), "w").write("<p>x</p>")
    homes = {k: home_src(os.path.join(work, "gui-home-" + k)) for k in tops}

    def run(k, args, more={}, stdin=b"", prog=None):
        t = tops[k]; cwd = os.path.join(t, "p")
        if k == "win":
            env = dict(wenv, ELM_HOME=dos(homes[k]), https_proxy="http://127.0.0.1:9", **more); cmd = ["wine", prog or os.path.join(t, "bin", "ficus.exe")]
        else:
            env = dict(os.environ, ELM_HOME=homes[k], https_proxy="http://127.0.0.1:9", **more); cmd = [os.path.join(t, "bin", "ficus")]
            for v in ("FICUS_HOME", "FICUS_CC"): env.pop(v, None)
        got = captured(cmd + args, cwd, env, stdin)
        return got[0], norm(got[1], t), norm(got[2], t)

    def both(name, args, code, has="", **more):
        g = {k: run(k, args, **more) for k in tops}
        right = g["ref"][0] == code and has in " ".join((g["ref"][1] + g["ref"][2]).split())
        say(g["win"] == g["ref"] and right, "gui.exe: %s: exit %d, equal to Linux" % (name, code), "\n".join("%s exit %d\n%s%s" % (k, *v) for k, v in g.items()))

    words = ["my page.html", "--size", "8x6", "--id", "a b", "--help", "--", "é λ", "", 'x"y', "back\\", "two  spaces", "a\tb", "naïve—λ"]
    both("every argument goes to the host (spaces, quotes, a backslash, an empty one, letters that are not ASCII)", ["gui", "run"] + words, 0, "[é λ] []")
    both("pack: the id from the name", ["gui", "pack", "p.html", "-o", "out/My App"], 0, "[--id] [my-app]")
    both("pack: --id", ["gui", "pack", "-o", "x", "--id=Other One λ", "p.html"], 0, "[--id] [Other One λ]")
    both("the exit code of the host", ["gui", "run", "p.html"], 69, "", more={"FAKE_EXIT": "69"})
    both("the host's output on stderr", ["gui", "run", "p.html"], 0, "to-stderr")
    both("standard input reaches the host", ["gui", "run", "p.html"], 0, "stdin:héllo λ", more={"FAKE_STDIN": "1"}, stdin="héllo λ\nrest\n".encode())
    both("a bad command line", ["gui", "run"], 64, "ficus gui run PAGE.html")
    both("--help", ["gui", "--help"], 0, "ficus gui pack PAGE.html")

    # no Linux twin: the crash code (32 bits), Ctrl+C, a missing host
    def show(*gs): return "\n".join("exit %d\n%s%s" % g for g in gs)
    t = tops["win"]; bat = os.path.join(t, "p", "code.bat")
    open(bat, "w", newline="").write('@"%s" gui run p.html\r\n@echo code %%errorlevel%%\r\n' % dos(os.path.join(t, "bin", "ficus.exe")))
    g = captured(["wine", "cmd", "/c", "code.bat"], os.path.join(t, "p"), dict(wenv, ELM_HOME=dos(homes["win"]), FAKE_CRASH="1"))
    say("code -1073741819" in g[1], "gui.exe: the exit code of a crash of the host, all 32 bits", show(g))
    g = captured(["wine", "cmd", "/c", "code.bat"], os.path.join(t, "p"), dict(wenv, ELM_HOME=dos(homes["win"]), FAKE_EXIT="3000000000"))
    say("code -1294967296" in g[1], "gui.exe: the exit code 3000000000 of the host", show(g))
    ctrlc = os.path.join(top, "ctrlc.exe"); shutil.copy(stand, ctrlc)
    if os.path.exists(os.path.join(t, "p", "ready")): os.remove(os.path.join(t, "p", "ready"))
    g = captured(["wine", ctrlc, "60", dos(os.path.join(t, "bin", "ficus.exe")), "gui", "run", "p.html"], os.path.join(t, "p"), dict(wenv, ELM_HOME=dos(homes["win"]), FAKE_WAIT="1"))
    say(g[1].strip() == "C000013A" and os.path.exists(os.path.join(t, "p", "ready")), "gui.exe: Ctrl+C ends the host, then ficus with its code", show(g))

    host = os.path.join(t, "share", "ficus", "gui-host.exe"); os.rename(host, host + ".off")
    for args in (["gui", "run", "p.html"], ["gui", "pack", "p.html", "-o", "x"]):
        g = run("win", args)
        say(g[0] == 1 and "NO GUI HOST FOR WINDOWS" in g[2] and "gui-host.exe" in g[2] and "TOP" in g[2], "gui.exe: %s with no host: exit 1 and the report names gui-host.exe" % " ".join(args[:2]), show(g))
    open(host, "w").write("not a program")
    g = run("win", ["gui", "run", "p.html"]); say(g[0] != 0 and g[0] != 69 and "gui-host.exe" in g[2], "gui.exe: a host that cannot be started: a failure with its name", show(g))
    os.remove(host); os.rename(host + ".off", host)

    # make --output=NAME.gui: without --target it is Windows's
    manifest = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": {"elm/core": "1.0.5", "elm/html": "1.0.1"}, "indirect": {"elm/json": "1.1.3", "elm/virtual-dom": "1.0.6"}}, "test-dependencies": {"direct": {}, "indirect": {}}}
    import json
    json.dump(manifest, open(os.path.join(t, "p", "elm.json"), "w"))
    make = ["make", "src/Main.elm", "--output=my app.gui"]
    a, b = run("win", make), run("win", make + ["--target=win64"])
    say(a[0] == 1 and a == b and "WINDOWS" in a[2].upper() and "gui-native-win64" in a[2], "gui.exe: make --output=x.gui without --target means --target=win64 (the report names the Windows files)", show(a, b))
    g = run("win", make + ["--target=wasm"])
    say(g[0] == 1 and "NO GUI HOST" in g[2] and "gui-native" not in g[2].replace("gui-native-win64", ""), "gui.exe: make --output=x.gui --target=wasm is kept as it is", show(g))
    if real: gui_real(say, captured, dos, wenv, exe, mingw, top, homes["win"], winhost, real, show)


def gui_real(say, captured, dos, wenv, exe, mingw, top, home, winhost, real, show):
    """the host's files of `real` (../gui-host-w4/dist), linked in as they are: an app made with --target=win64 and with win64-wasm"""
    t = os.path.join(top, "real"); shutil.rmtree(t, ignore_errors=True); share = os.path.join(t, "share", "ficus"); os.makedirs(os.path.join(t, "bin")); os.makedirs(share); os.makedirs(os.path.join(t, "p", "src"))
    shutil.copy(exe, os.path.join(t, "bin", "ficus.exe"))
    for f in os.listdir(real):
        if f not in ("gui-host", "gui-native"): os.symlink(os.path.abspath(os.path.join(real, f)), os.path.join(share, f))
    if winhost: os.symlink(os.path.abspath(winhost), os.path.join(share, "llvm-mingw"))
    import json
    json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": {"elm/core": "1.0.5", "elm/html": "1.0.1"}, "indirect": {"elm/json": "1.1.3", "elm/virtual-dom": "1.0.6"}}, "test-dependencies": {"direct": {}, "indirect": {}}}, open(os.path.join(t, "p", "elm.json"), "w"))
    open(os.path.join(t, "p", "src", "Main.elm"), "w").write("module Main exposing (main)\n\nimport Html\n\n\nmain =\n    Html.text \"hello λ\"\n")
    env = dict(wenv, ELM_HOME=dos(home), https_proxy="http://127.0.0.1:9")
    for name, args, out in (("--target=win64", ["--target=win64"], "app1.exe"), ("no --target", [], "app2.exe"), ("--target=win64-wasm", ["--target=win64-wasm"], "app3.exe")):
        g = captured(["wine", os.path.join(t, "bin", "ficus.exe"), "make", "src/Main.elm", "--output=" + out[:-4] + ".gui"] + args, os.path.join(t, "p"), env)
        made = os.path.join(t, "p", out); there = os.path.exists(made) and open(made, "rb").read(2) == b"MZ"
        if "wasm" in name:
            # what is missing: a wasi-sdk that runs on Windows (here \opt\wasi-sdk is the Linux one); the report must say so, not hide it
            ok = there or (g[0] == 1 and "WASM COMPILE FAILED" in g[2] + g[1] and "wasi-sdk" in g[2] + g[1])
            say(ok, "gui.exe real files: make --output=.gui %s: %s" % (name, "writes %s" % out if there else "not made, needs a wasi-sdk for Windows (reported)"), show(g))
        else:
            say(g[0] == 0 and there, "gui.exe real files: make --output=.gui %s writes %s" % (name, out), show(g))
    # the real host through `gui`: pack writes an app, run starts the window, which needs the Edge WebView2 runtime that this Wine does not have
    open(os.path.join(t, "p", "page.html"), "w").write("<p>hi</p>")
    # the window loop of this Wine never ends: 25 s, then it is ended (by timeout, for this test)
    q = subprocess.run(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "25", "wine", os.path.join(t, "bin", "ficus.exe"), "gui", "run", "page.html"],
                       cwd=os.path.join(t, "p"), env=env, capture_output=True, text=True, errors="replace")
    say("WebView2" in q.stdout + q.stderr, "gui.exe real files: gui run starts the real host, which says that it needs WebView2 (the window loop of this Wine is ended after 25 s)", q.stdout[-800:] + q.stderr[-800:])
    g = captured(["wine", os.path.join(t, "bin", "ficus.exe"), "gui", "pack", "page.html", "-o", "packed λ.exe"], os.path.join(t, "p"), env)
    made = os.path.join(t, "p", "packed λ.exe")
    say(g[0] == 0 and os.path.exists(made) and open(made, "rb").read(2) == b"MZ" and b"<p>hi</p>" in open(made, "rb").read(), "gui.exe real files: gui pack writes an app with the page in it", show(g))
