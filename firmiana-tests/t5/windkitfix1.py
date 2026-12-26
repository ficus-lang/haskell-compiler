#!/usr/bin/env python3
"""windkitfix1.py: what WIN-FIX1 adds to the kit of windkit4.py (and so to windkitgit.py's), used by windkit4.py; also the builder of the
kit WIN-FIX1: windkitfix1.py --exe fmn.exe --ref FIRMIANA --out DIR [--wine DIR] is windkitgit.py with the name WIN-FIX1.

  cases      host|..: Hosts of ::1 in other forms on ::1 (the line names the Host the reactor got when it answers 421); cache4|readonly
             and cache4|folder (windkitfix1.c)
  project    projects/cache4: an application of the kit's package home
  ps1        reactor.ps1: a 421 names the Host the reactor got; [0:0:0:0:0:0:0:1] asked too; a `note` line with the Host line that
             Invoke-WebRequest sends for http://[::1]:P/ (to a listener of the script itself: not a check, a record for the next run)
  RUN.txt    the consoles are pseudoconsoles now (no windows open); where d.dat is; the two CACHE-4 cases"""
import os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))

# (name, Host, status): on ::1 while the server of `serve` runs; PORT is its port
HOSTS = [("::1 full form", "[0:0:0:0:0:0:0:1]:PORT", 200), ("::1 leading zeros", "[0000:0000:0000:0000:0000:0000:0000:0001]:PORT", 200),
         ("::1 with a zone", "[::1%251]:PORT", 200), ("::1 as IPv4 at the end", "[::0.0.0.1]:PORT", 200), ("::1 without a port", "[::1]", 200),
         ("another site", "evil.example:PORT", 421), ("IPv4 through IPv6", "[::ffff:127.0.0.1]:PORT", 421)]

CACHE4_ELM_JSON = """{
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
CACHE4_MAIN = 'module Main exposing (main)\n\nimport Html\n\n\nmain =\n    Html.text "CACHE-4 on Windows"\n'

PS1_ASK_OLD = """  } catch [System.Net.WebException] {
    if ($_.Exception.Response) { return @([int]$_.Exception.Response.StatusCode, '') }"""
PS1_ASK_NEW = """  } catch [System.Net.WebException] {
    if ($_.Exception.Response) {
      $body = ''
      try { $sr = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream()); $body = $sr.ReadToEnd(); $sr.Close() } catch { }
      return @([int]$_.Exception.Response.StatusCode, $body)
    }"""
PS1_SAY_OLD = """  Say (($got[0] -eq $c[1]) -and ($content.Contains($c[2]))) ("PowerShell: Invoke-WebRequest $url gives " + $c[1] + " (" + $got[0] + ")")"""
PS1_SAY_NEW = """  $named = ''
  if (($got[0] -eq 421) -and ($content -match 'The request named: ([^\\r\\n]*)')) { $named = '; the reactor got Host: ' + $Matches[1] }
  Say (($got[0] -eq $c[1]) -and ($content.Contains($c[2]))) ("PowerShell: Invoke-WebRequest $url gives " + $c[1] + " (" + $got[0] + $named + ")")"""
PS1_URL_OLD = """    @('http://[::1]:PORT/notes.txt', 200, '0123456789abcdefghijklmnopqrstuvwxyz'),"""
PS1_URL_NEW = PS1_URL_OLD + """
    @('http://[0:0:0:0:0:0:0:1]:PORT/notes.txt', 200, '0123456789abcdefghijklmnopqrstuvwxyz'),"""
PS1_END_OLD = """Stop-Process -Id $p.Id -Force
"""
PS1_END_NEW = PS1_END_OLD + """# WIN-FIX1: the Host line that Invoke-WebRequest sends for http://[::1]:P/ (to a listener of this script, in a job of its own): a note
try {
  $cap = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::IPv6Loopback, 0); $cap.Start(); $cport = $cap.LocalEndpoint.Port
  $job = Start-Job -ScriptBlock { param($u) try { Invoke-WebRequest -UseBasicParsing -Uri $u -TimeoutSec 30 | Out-Null } catch { } } -ArgumentList "http://[::1]:$cport/notes.txt"
  $accept = $cap.AcceptTcpClientAsync()
  if ($accept.Wait(60000)) {
    $client = $accept.Result; $stream = $client.GetStream(); $stream.ReadTimeout = 10000
    $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::ASCII)
    $hostLine = '(no Host line)'
    while ($true) { $l = $reader.ReadLine(); if (($l -eq $null) -or ($l -eq '')) { break }; if ($l -match '^Host:') { $hostLine = $l } }
    $answer = [System.Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Length: 2`r`nConnection: close`r`n`r`nok")
    $stream.Write($answer, 0, $answer.Length); $client.Close()
    $note = "note PowerShell: Invoke-WebRequest http://[::1]:$cport/notes.txt sends  $hostLine"
  } else { $note = "note PowerShell: Invoke-WebRequest http://[::1]:$cport/notes.txt did not connect within 60 s" }
  $cap.Stop()
  Wait-Job $job -Timeout 30 | Out-Null; Remove-Job $job -Force
} catch { $note = 'note PowerShell: the Host of Invoke-WebRequest could not be recorded: ' + $_.Exception.Message }
Write-Host $note
Add-Content -Path $results -Value $note -Encoding UTF8
"""

RUN_WINDOWS_OLD = """    Two windows open and close by themselves for some seconds each (consoles typed at by wincon.exe): leave them alone."""
RUN_WINDOWS_NEW = """    The repl is typed at on consoles of its own that are not shown (pseudoconsoles, as Windows Terminal makes them: Ctrl+C there
    is the Ctrl+C of a keyboard). results.txt says "consoles: pty". No window should open; if one does, leave it alone.
    One case changes the rights of a folder in the kit (work\\N\\cache4-folder\\elm-stuff\\0.19.3-firmiana: no writing for you) and
    gives them back at once; if run.bat was stopped right then, give them back with
        icacls work\\N\\cache4-folder\\elm-stuff\\0.19.3-firmiana /reset"""
RUN_RESULTS_OLD = """ 3. It ends with  ---- N passed, M failed"""
RUN_RESULTS_NEW = """ 3. The cache files of a project are in its folder elm-stuff\\0.19.3-firmiana (d.dat there; not elm-stuff\\0.19.3, which is Elm's).
    Lines that begin with "note" are records for the next fix, not checks (one says what Host PowerShell sends for [::1]).
    It ends with  ---- N passed, M failed"""


def cases():
    return ["host|%s|%s|%d" % (n, h, s) for n, h, s in HOSTS] + ["cache4|readonly", "cache4|folder"]


def put_project(kit):
    d = os.path.join(kit, "projects", "cache4")
    os.makedirs(os.path.join(d, "src"))
    open(os.path.join(d, "elm.json"), "w", newline="\n").write(CACHE4_ELM_JSON)
    open(os.path.join(d, "src", "Main.elm"), "w", newline="\n").write(CACHE4_MAIN)


def ps1(text):
    for old, new in ((PS1_ASK_OLD, PS1_ASK_NEW), (PS1_SAY_OLD, PS1_SAY_NEW), (PS1_URL_OLD, PS1_URL_NEW), (PS1_END_OLD, PS1_END_NEW)):
        if text.count(old) != 1: sys.exit("windkitfix1: reactor.ps1 has not the text to change: %r" % old[:60])
        text = text.replace(old, new)
    return text


def run_txt(text):
    for old, new in ((RUN_WINDOWS_OLD, RUN_WINDOWS_NEW), (RUN_RESULTS_OLD, RUN_RESULTS_NEW)):
        if text.count(old) != 1: sys.exit("windkitfix1: RUN.txt has not the text to change: %r" % old[:60])
        text = text.replace(old, new)
    return text


if __name__ == "__main__":
    sys.exit(subprocess.run([sys.executable, os.path.join(HERE, "windkitgit.py"), "--name", "WIN-FIX1"] + sys.argv[1:]).returncode)
