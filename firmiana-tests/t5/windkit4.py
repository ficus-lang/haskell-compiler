#!/usr/bin/env python3
"""windkit4.py --exe fmn.exe --ref FIRMIANA --out DIR [--wine PREFIX]
WIN-D4b-4 (docs/notes/WIN-D4B.md): a kit to try `fmn repl` and `fmn reactor` on a real Windows: fmn.exe, a small package home, kit4.exe
(windkit4.c: the repl through a pipe and at a console typed at by wincon.exe, the reactor's answers, a port in use, Ctrl+C), reactor.ps1 (the same
server asked by PowerShell's Invoke-WebRequest), and RUN.txt with what is done by hand: the repl at a console, a page in Edge, the firewall.
The expected texts are the Linux compiler REF's (the same commit) and what the Windows rules give. DIR/firmiana-win-kit-WIN-D4B4-COMMIT and its
.zip. --wine: the kit is tried in a copy under Wine (kit4.exe only: Wine has no PowerShell), with winstand.exe as node.exe."""
import argparse, hashlib, os, re, shutil, socket, subprocess, sys, zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import e1build
import e1smoke
import reactorcmds
import replcmds
import winreactor
import winrepl
import windkitfix1
import winsmoke

ROOT = e1build.ROOT
PACKAGES = ["elm/core", "elm/html", "elm/json", "elm/virtual-dom", "elm/browser", "elm/time", "elm/url"]
# names that a Windows folder cannot hold
NOT_ON_WINDOWS = {"back\\slash", "trail.", "space ", "con", "nul.txt", "a:b.txt", "ctl\x01.txt"}
# the scripts of winrepl.CONSOLE: on Windows wincon.exe types them at a pseudoconsole (WIN-FIX1: \\c and ctrlc are the Ctrl+C of a keyboard
# there; the key events of WriteConsoleInputW never were), under Wine with key events (Ctrl+C the key, which Wine's console makes a signal
# of while a read waits, and ctrlc GenerateConsoleCtrlEvent)
# (name, target, status, the body is compared): GET with Host localhost:P on 127.0.0.1, unless the name says ::1
GETS = [("index", "/", 200, False), ("A.elm", "/src/A.elm", 200, True), ("B.fmn", "/src/B.fmn", 200, True), ("Bad.elm", "/src/Bad.elm", 200, False),
        ("notes", "/notes.txt", 200, True), ("notes on ::1", "/notes.txt", 200, True), ("elm.js", "/_elm/elm.js", 200, True), ("folder", "/src", 302, False),
        ("not found", "/nope.txt", 404, True), ("dot dot", "/src/../notes.txt", 404, False), ("dot dot beside", "/../secret.txt", 404, False),
        ("encoded dot dot", "/%2E%2E/%2E%2E/Windows/win.ini", 404, False), ("drive", "/C:/Windows/win.ini", 404, False),
        ("double slash", "//sub", 404, False), ("NUL in the path", "/notes.txt%00.png", 400, False), ("bad UTF-8", "/%FF%FE", 400, False),
        ("upper case finds the file (shown as code: the type of .TXT is not known)", "/NOTES.TXT", 200, False)] + \
       [("windows " + t, t, s, False) for t, s in winreactor.EXTRA if t not in ("/NOTES.TXT",)]
RUN = """fmn repl and fmn reactor on Windows: test kit WIN-D4b-4, commit {commit}

Needs: Windows 10 or 11 on x86_64, and Node.js (https://nodejs.org, the LTS installer; `node --version` in a new Command Prompt must answer).
Without node the repl cases fail; the reactor cases still run. No administrator rights are needed; nothing leaves this computer.

A. Automatic (about 3 minutes)
 1. Unzip the whole folder to a short path, for example C:\\firmiana-kit4 (not from inside the zip).
 2. Double-click run.bat. If SmartScreen asks: More info, Run anyway. Windows Firewall should NOT ask anything here (all is on
    127.0.0.1 and ::1); if it does, write down its exact words, then press Cancel.
    Two windows open and close by themselves for some seconds each (consoles typed at by wincon.exe): leave them alone.
 3. It ends with  ---- N passed, M failed  (twice: kit4.exe, then reactor.ps1). Send back results.txt, and when a line says FAIL,
    the newest folder work\\1, work\\2, .. as a zip.

B. By hand: the repl at a console (10 minutes). Open "Command Prompt" (Win+R, cmd, Enter), then:
    cd /d C:\\firmiana-kit4\\firmiana-win-kit-WIN-D4B4-{commit}
    set FIRMIANA_HOME=%CD%\\home
    chcp 850
    bin\\fmn.exe repl
 Type each line below and press Enter; what should appear is after "->":
  1. "héllo ü"                       -> "héllo ü" : String       (type é and ü with your keyboard, or paste: right-click)
  2. paste this line with a right-click: "λ → ✓"   -> "λ → ✓" : String   (letters outside code page 850)
  3. 1 + 22, then Backspace once, then Enter -> 3 : number
  4. Up arrow                        -> the line 1 + 2 comes back (the console's own history); Esc to clear it
  5. type  40 +  and press Ctrl+C (not Enter) -> a new line with  >  ; then  7  -> 7 : number
  6. (1 +   then Enter               -> a line  |  ; press Ctrl+C -> a new  >  ; then  8  -> 8 : number
  7. loop n = if n < 0 then n else loop (n + 1)   -> <function> : number -> number
  8. loop 0, wait 3 seconds (nothing comes: it runs for ever), Ctrl+C -> <cancelled> and a new  >
  9. loop                            -> <function> : number -> number   (the session is still there)
 10. Ctrl+Z, then Enter              -> back at the Command Prompt; then  echo %ERRORLEVEL%  -> 0
     (in PowerShell, as Windows Terminal opens it, type instead:  echo $LASTEXITCODE  -> 0)
 11. Again  bin\\fmn.exe repl  and Ctrl+C at the empty prompt -> a new  >  (it goes on); Ctrl+Break -> it ends.
 12. Once more in Windows Terminal (Windows 11: right-click the Start button, Terminal), steps 1, 3, 5, 8, 10.
 Write down every line where something else came, with the exact text (a photo of the window is fine).

C. By hand: a page in Edge, and the firewall (5 minutes). In the Command Prompt of B:
    cd projects\\reactor
    ..\\..\\bin\\fmn.exe reactor
 It says "Go to http://localhost:8000 to see your project dashboard." Did Windows Firewall ask anything? (expected: no)
  1. Open http://localhost:8000 in Edge: the list of files; README.md is shown below it.
  2. Click src, then A.elm: a page "Hello from A". Back, B.fmn: "Hello from B, a Firmiana file". Back, Bad.elm: a page with a TYPE MISMATCH.
  3. Open http://127.0.0.1:8000/notes.txt and http://[::1]:8000/notes.txt: the same line 0123456789abcdefghijklmnopqrstuvwxyz.
  4. Open http://localhost:8000/notes.txt. (with the dot at the end), http://localhost:8000/con and http://localhost:8000/notes.txt::$DATA:
     each must be a page "File not found" (Edge itself may drop the dot at the end: then it shows the file, which is right).
  5. Ctrl+C in the Command Prompt: the server ends (the prompt comes back).
  6. ..\\..\\bin\\fmn.exe reactor --host=0.0.0.0   Here Windows Firewall should ask whether fmn.exe may use networks.
     Write down what it says, then press Cancel. Open http://localhost:8000 again: it works. Ctrl+C.
 Send back what you wrote down with results.txt.
"""
REACTOR_PS1 = r"""# reactor.ps1 (WIN-D4b-4): `fmn reactor` asked by Invoke-WebRequest, as a user's script would. Appends to results.txt.
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $MyInvocation.MyCommand.Path
$results = Join-Path $kit 'results.txt'
$env:FIRMIANA_HOME = Join-Path $kit 'home'
$env:https_proxy = 'http://127.0.0.1:9'
$env:http_proxy = 'http://127.0.0.1:9'
$passed = 0; $failed = 0
function Say($ok, $text) {
  $script:passed += [int]$ok; $script:failed += [int](-not $ok)
  $line = $(if ($ok) { 'ok   ' } else { 'FAIL ' }) + $text
  Write-Host $line
  Add-Content -Path $results -Value $line -Encoding UTF8
}
$work = Join-Path $kit ('work\ps-' + (Get-Date -Format 'HHmmss'))
New-Item -ItemType Directory -Path $work | Out-Null
$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0); $listener.Start(); $port = $listener.LocalEndpoint.Port; $listener.Stop()
$out = Join-Path $work 'out.txt'; $err = Join-Path $work 'err.txt'
$p = Start-Process -FilePath (Join-Path $kit 'bin\fmn.exe') -ArgumentList 'reactor', "--port=$port" -WorkingDirectory (Join-Path $kit 'projects\reactor') `
     -RedirectStandardOutput $out -RedirectStandardError $err -WindowStyle Hidden -PassThru
for ($i = 0; $i -lt 1200; $i++) {
  if ((Test-Path $out) -and ((Get-Content -Raw $out) -match 'Go to ')) { break }
  if ($p.HasExited) { break }
  Start-Sleep -Milliseconds 100
}
Say (-not $p.HasExited) "PowerShell: fmn reactor listens on port $port"
function Ask($url) {
  try {
    $r = Invoke-WebRequest -UseBasicParsing -Uri $url -TimeoutSec 300
    return @([int]$r.StatusCode, $r.Content)
  } catch [System.Net.WebException] {
    if ($_.Exception.Response) { return @([int]$_.Exception.Response.StatusCode, '') }
    return @(0, $_.Exception.Message)
  }
}
foreach ($c in @(
    @('http://localhost:PORT/', 200, 'README'),
    @('http://localhost:PORT/src/A.elm', 200, 'Hello from A'),
    @('http://localhost:PORT/src/B.fmn', 200, 'Hello from B, a Firmiana file'),
    @('http://127.0.0.1:PORT/notes.txt', 200, '0123456789abcdefghijklmnopqrstuvwxyz'),
    @('http://[::1]:PORT/notes.txt', 200, '0123456789abcdefghijklmnopqrstuvwxyz'),
    @('http://localhost:PORT/_elm/elm.js', 200, ''),
    @('http://localhost:PORT/nope.txt', 404, ''),
    @('http://localhost:PORT/com1.txt', 404, ''),
    @('http://localhost:PORT/con', 404, ''))) {
  $url = $c[0].Replace('PORT', "$port")
  $got = Ask $url
  $content = [string]$got[1]
  Say (($got[0] -eq $c[1]) -and ($content.Contains($c[2]))) ("PowerShell: Invoke-WebRequest $url gives " + $c[1] + " (" + $got[0] + ")")
}
Stop-Process -Id $p.Id -Force
$line = "---- PowerShell: $passed passed, $failed failed"
Write-Host $line
Add-Content -Path $results -Value $line -Encoding UTF8
"""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", required=True); ap.add_argument("--ref", required=True); ap.add_argument("--out", required=True); ap.add_argument("--wine")
    ap.add_argument("--mingw", default=os.path.join(os.path.dirname(ROOT), "tools", "llvm-mingw-20261202", "bin", "x86_64-w64-mingw32-clang"))
    a = ap.parse_args()
    ref = os.path.abspath(a.ref)
    commit = subprocess.run(["git", "rev-parse", "--short=8", "HEAD"], cwd=ROOT, capture_output=True, text=True, check=True).stdout.strip()      # the tests' commit
    kit = os.path.join(os.path.abspath(a.out), "firmiana-win-kit-WIN-D4B4-" + commit)
    if os.path.exists(kit): sys.exit("windkit4: %s is there already" % kit)
    for d in ("bin", "expected", "repl", "projects"): os.makedirs(os.path.join(kit, d))
    shutil.copy(a.exe, os.path.join(kit, "bin", "fmn.exe"))
    for src, out, libs in (("windkit4.c", "kit4.exe", ["-lws2_32", "-ladvapi32"]), ("wincon.c", "wincon.exe", [])):     # with windkitfix1.c, winconpty.h
        subprocess.run([a.mingw, "-O1", "-w", "-municode", os.path.join(HERE, src), "-static", "-o", os.path.join(kit, out)] + libs, check=True)
    home = os.path.join(kit, "home", "0.19.3", "packages"); src = os.path.join(e1smoke.HOME_SRC, "packages")
    for p in PACKAGES: shutil.copytree(os.path.join(src, p), os.path.join(home, p), ignore=shutil.ignore_patterns("artifacts*"))
    shutil.copy(os.path.join(src, "registry.dat"), home)

    # what Linux says, with a copy of the same home
    lin = os.path.join(os.path.abspath(a.out), "linux-d4b4-" + commit); shutil.rmtree(lin, ignore_errors=True); os.makedirs(lin)
    shutil.copytree(os.path.join(kit, "home"), os.path.join(lin, "home"))
    env = dict(e1smoke.env_for(os.path.join(lin, "home")), http_proxy="http://127.0.0.1:9", https_proxy="http://127.0.0.1:9")
    env["FIRMIANA_HOME"] = env.pop("ELM_HOME")
    cases = []
    def put(name, data): open(os.path.join(kit, name), "wb").write(data if isinstance(data, bytes) else data.encode())
    for name, stdin, args in replcmds.CASES:
        key = "repl-" + re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")
        p = subprocess.run(winsmoke.CAP + [ref, "repl"] + args, cwd=lin, env=env, input=stdin.encode(), capture_output=True)
        put("repl/%s.in" % key, stdin); put("expected/%s.out" % key, p.stdout); put("expected/%s.err" % key, p.stderr); put("expected/%s.code" % key, "%d\n" % p.returncode)
        cases.append("|".join(["pipe", key] + args))
    for i, (name, cp, steps, want, code) in enumerate(winrepl.CONSOLE):
        key = "console-%d" % (i + 1)
        # WIN-FIX1: WINE lines stay (wincon.exe does them under Wine only); ctrlc stays (wincon's pty mode on Windows: the key of a keyboard)
        put("repl/%s.script" % key, "\r\n".join({"file MARK": "sleep 4000"}.get(s, s) for s in steps) + "\r\n")
        put("expected/%s.want" % key, "\n".join(w.replace("\n", "\\n") for w in want) + "\n"); put("expected/%s.code" % key, "%d\n" % code)
        cases.append("console|%s|%s|--no-colors" % (key, cp))

    # the reactor's project, the answers of the Linux reactor
    proj = os.path.join(kit, "projects", "reactor")
    reactorcmds.write_project(proj)
    for f in NOT_ON_WINDOWS: os.remove(os.path.join(proj, f))
    for f, data in winreactor.MORE_FILES: open(os.path.join(proj, f), "wb").write(data)
    open(os.path.join(kit, "projects", "secret.txt"), "w").write("beside the project: never served\n")
    put("projects/ctrlc.script", "wait 1 Go to\r\nsleep 500\r\nctrlc\r\n")
    shutil.copytree(proj, os.path.join(lin, "reactor")); shutil.copy(os.path.join(kit, "projects", "secret.txt"), lin)
    s = reactorcmds.Server(ref, lin, "reactor", ["--port=PORT"], project=False)
    cases.append("serve")
    for i, (name, target, status, body) in enumerate(GETS):
        key = "%d-%s" % (i + 1, re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-"))
        address = "::1" if "::1" in name else "127.0.0.1"
        if body:
            g = reactorcmds.request(s.port, target, address=address)
            if g[0] != status: sys.exit("windkit4: Linux gives %s for %s" % (g[0], target))
            put("expected/get-%s.body" % key, g[2])
        cases.append("get|%s|%s|%s|%d" % (key, address, target, status))
    cases += ["host|" + c.split("|", 1)[1] for c in windkitfix1.cases() if c.startswith("host|")]     # WIN-FIX1: while the server runs
    s.stop()
    cases.append("stop")
    cases += ["port|127.0.0.1", "port|::1", "ctrlc|ctrlc"] + [c for c in windkitfix1.cases() if c.startswith("cache4|")]
    windkitfix1.put_project(kit)
    put("expected/ctrlc.code", "0xC000013A\n")
    blocker = socket.socket(); blocker.bind(("127.0.0.1", 0)); blocker.listen(1); taken = blocker.getsockname()[1]
    p = subprocess.run(winsmoke.CAP + [ref, "reactor", "--port=%d" % taken], cwd=lin, env=env, capture_output=True)
    blocker.close()
    put("expected/reactor-port.err", p.stderr.replace(str(taken + 1).encode(), b"PORT1").replace(str(taken).encode(), b"PORT")); put("expected/reactor-port.code", "%d\n" % p.returncode)
    put("cases.txt", "\r\n".join(cases) + "\r\n")
    put("RUN.txt", windkitfix1.run_txt(RUN.format(commit=commit)).replace("\n", "\r\n"))
    put("reactor.ps1", "\ufeff" + windkitfix1.ps1(REACTOR_PS1).replace("\n", "\r\n"))
    put("run.bat", "\r\n".join(["@echo off", "chcp 65001 >nul", 'cd /d "%~dp0"', "echo fmn.exe repl and reactor on Windows, kit WIN-D4b-4, commit " + commit + "> results.txt", "ver >> results.txt",
                                "where node >> results.txt 2>&1", "kit4.exe", "powershell -NoProfile -ExecutionPolicy Bypass -File reactor.ps1", "echo.", "echo Done. Please send back results.txt, and see RUN.txt for the steps by hand.", "pause", ""]))
    shutil.rmtree(lin)
    z = kit + ".zip"
    with zipfile.ZipFile(z, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as f:
        for where, dirs, names in os.walk(kit):
            dirs.sort()
            for n in sorted(names): q = os.path.join(where, n); f.write(q, os.path.relpath(q, os.path.dirname(kit)))
    print("%s\nsha256 %s, %d bytes, %d cases" % (z, hashlib.sha256(open(z, "rb").read()).hexdigest(), os.path.getsize(z), len(cases)))
    if a.wine:
        t = os.path.join(os.path.abspath(a.wine), "try"); shutil.rmtree(t, ignore_errors=True); os.makedirs(t)
        zipfile.ZipFile(z).extractall(t)
        k = os.path.join(t, os.path.basename(kit))
        wenv = dict(os.environ, WINEPREFIX=os.path.join(os.path.abspath(a.wine), "wine"), WINEDEBUG="-all", WINEDLLOVERRIDES="mscoree,mshtml=")
        nodebin = os.path.join(os.path.abspath(a.wine), "node bin"); os.makedirs(nodebin, exist_ok=True)
        subprocess.run([a.mingw, "-O1", "-w", "-municode", os.path.join(HERE, "winstand.c"), "-static", "-lws2_32", "-o", os.path.join(nodebin, "node.exe")], check=True)
        node = winrepl.Node(os.path.join(os.path.abspath(a.wine), "node-running"))
        wenv.update(FIRMIANA_STANDIN=node.env, WINEPATH="Z:" + nodebin.replace("/", "\\"))
        subprocess.run(winsmoke.CAP + ["wine", "kit4.exe"], cwd=k, env=wenv, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        print(open(os.path.join(k, "results.txt"), errors="replace").read())


if __name__ == "__main__":
    main()
