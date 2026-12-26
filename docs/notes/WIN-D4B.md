# WIN-D4b: `reactor` and `repl` in the self-hosted compiler (design, 2026-12-17; the server, D4b-2, and reactor, D4b-3, are at the end)

Branch `design/win-d4b` from feat/win-d4a 10f51dc2. No code. Measured with `t5 preview` on that commit, `elmficWIND4A` and the stage 1 of WIN-D4a, on Linux.
`publish` is not part of this note (5 UNMAPPED: a file's size, and pipes for git).

## 1. What t5 does not have

UNMAPPED places in the modules of the two commands. Everything below them (`Build.fromRepl`, `Generate.repl`, `Generate.dev`, the pages of `Develop.Generate.*`) is mapped.

| Needs | `Develop` | `Develop.StaticFiles` | `Repl` |
|---|---|---|---|
| Server: Snap, and code in its monad | 49 | | |
| Line editing: Haskeline, and code in its monad | | | 35 |
| `StateT` over IO (only for the completion) | | | 6 |
| `HashMap` | 3 | 3 | |
| Template Haskell: 4 files and the compiled front end | | 5 | |
| A pipe to a child (`CreatePipe`) | | | 1 |
| Small: `liftIO`, `guard`, `<\|>`, `concat`, a lambda's pattern | 14 | | 4 |
| **Total** (different constructs) | **66** (33) | **8** (5) | **46** (24) |
| Web sockets, file watching, threads | 0 | 0 | 0 |

The zeros: `Develop/Socket.hs` has all three, but it is dead code. It is not in `elm.cabal`, nothing imports it, and neither fsnotify nor websockets is a dependency.
Snap runs its own threads inside the library.

`HostReactor.hs` and `WasmReactor.hs` are something else (compiled programs for the GUI host and WASM), and are translated already.

## 2. Server

Firmiana's runtime has no HTTP server. `fmn_http.h` is the client of elm/http, for WASM only. What exists is the event loop, which can watch sockets on Linux and Windows
(`fmn_ffi_watch`, WIN-B).

| | Server in Firmiana on the event loop | Small C server in the kernel |
|---|---|---|
| Lines | ~250 C (sockets) + ~350 Firmiana (parsing, connections) | ~350 C + ~80 Firmiana |
| Risk | first use of asynchronous externs inside the compiler; a public API if users are to have it | HTTP parsing in C: needs hostile input and a sanitizer run |
| Windows | WIN-B's loop, seen only under Wine | Winsock differs in about 40 lines (`WSAPoll`, `closesocket`) |

**Recommendation: the C server** (`t5_serve.c`). One thread, `poll` over at most 64 connections, so that a connection on which the browser sends nothing blocks nobody. `GET` and `HEAD`,
headers of at most 16 KB, always `Connection: close`. It hands Firmiana a method, a path and three headers; Firmiana answers with a status, headers, and bytes or a file.

**Compile in a child process:** for an `.elm` page the server starts its own executable with a hidden command and sends what it writes. A fault of the compiler (`T5.Crash`)
cannot be caught in Firmiana and would end the server. Many compiles in one process are also untested. A child costs little: `make` with everything cached takes 33 ms
in total, and `Develop.hs` reads the caches again for every request anyway.

**Must stay as it is** (seen with curl): `/sub` goes to `/sub/` with 302; `Last-Modified` with 304; one `Range` with 206; 404 for `..`; an unknown type is shown as code;
the page of `A.elm` equals `make --output=a.html` byte for byte; compile errors are a page with status 200.

**Two things to decide:**

- The server listens on 0.0.0.0, as Elm's does. Everybody in the network can read the project's folder, hidden files included. I recommend 127.0.0.1. On Windows that should also
  avoid the firewall's question (not checked).
- Only `.elm` is compiled: `F.fmn` is shown as source, and the file list does not offer it as a program. This is a gap in our Haskell compiler too; about 5 lines.

**Static files:** four files (70 KB) and the front end, compiled from `reactor/src` (197 KB). A script writes them as C arrays into the build folder,
with the front end made by the compiler that builds stage 1. `fmn` stays one file.

## 3. File watching

The Haskell reactor promises the page **nothing**: no socket, no script that asks for changes, and `_elm/waiting.gif` gives 404. A reload compiles again; that is all.

**Recommendation: none in D4b.** If live reload is wanted later, for both compilers:

| | Lines | Remarks |
|---|---|---|
| inotify and ReadDirectoryChangesW | ~350 | two systems, macOS a third; editors that replace files |
| Polling modification times | ~80 | the project's source files every 500 ms; one code for all systems |

Then polling, with server-sent events instead of web sockets: an ordinary HTTP answer that stays open.

## 4. repl

**How expressions run:** the state is only source text: the imports, types and definitions so far. Each input becomes a whole module `Elm_Repl`, compiled to JavaScript and piped into a new `node`.
So it needs node (or `nodejs`, or `--interpreter`). The C backend would remove node but need a C compiler, be slower for each line (not measured), and its `Debug.toString` has no colours.
**Keep node.**

**What users have today** (seen in a terminal):

| Feature | Without Haskeline |
|---|---|
| Multi-line input: `\| ` until the input is complete | stays: `categorize` is mapped |
| Prefilled text (`f ` after a type annotation) | goes with plain input: the user types it, as Haskeline does on a pipe |
| History in a file, arrow keys | needs an editor |
| Completion of `:` commands and of names defined in the session (not `List.map`) | needs an editor |
| Ctrl+C drops the line or stops the evaluation; Ctrl+D ends | about 40 lines of C |
| Input from a pipe, prompts printed | stays |

**The choices:**

| | Lines | Licence | Remarks |
|---|---|---|---|
| Plain lines | ~60 | | `Console.readLine` exists, with the Windows console too. That console edits lines and has a history itself (not checked); on Linux users can run `rlwrap` |
| Our own editor | ~450 C | | two terminals, wide characters, pasted text, resizing: many small faults |
| isocline 1.1.0 | 10,700 C | MIT | Linux, macOS, Windows; multi-line, history, completion; no prefilled text in its API |
| linenoise | 2,400 C | BSD-2-Clause | UTF-8, history, completion; no Windows |

**Recommendation: plain lines first, then isocline** if the testers ask for it.

**Each evaluation in a child process**, as in the server: the parent keeps the state and reads lines; the child compiles and runs node, and its exit code says whether the new state counts.
A fault of the compiler then loses one input instead of the session, and Ctrl+C ends the child.

**To know:** the repl is plain Elm. `import Vector` fails even outside a project, and the first line says "Elm 0.19.3". Firmiana syntax is a small change to `Build.fromRepl`
(the parser has the switch), but a decision for both compilers.

## 5. What the first release could leave out

| Left out | What users miss | Advice |
|---|---|---|
| `repl` | Elm's guide and books begin with it | keep, with plain lines |
| Editing and history on Linux | the arrow keys | leave out |
| `reactor` | the file list, the page of packages, errors in the browser. Instead: `make --output=x.html` and open the file | keep; leave out first if time is short |
| Live reload | nothing: it never existed | leave out |

This matters for Windows first: the Linux release can stay the Haskell compiler.

## 6. Slices

| Slice | Content | Lines | Risk |
|---|---|---|---|
| D4b-1 `repl` | `ReplInput.hs` (Haskeline) with a kernel twin; `Repl.hs` without `InputT` and `StateT`; the evaluating child; Ctrl+C | 350 + 150 tests | the Haskell repl changes too: Haskeline has to work from plain IO (`System.Console.Haskeline.IO`, not tried) |
| D4b-2 server | `t5_serve.c`, Linux and Windows; tests with hostile requests, ASan | 430 + 150 | parsing; connections that stay open |
| D4b-3 `reactor` | the rules of `Develop.hs` in a module without Snap, used by both compilers; static files; the compiling child | 350 + 200 | a difference from Snap in paths or headers |
| D4b-4 Windows | `winself` cases, then the kit: console input, Ctrl+C, firewall, `\` and drives in URLs | 100 + 100 | Wine's console is not Windows' |
| later | isocline (~150 to connect it); live reload (~80) | | |

**Order:** as numbered. D4b-1 is useful alone, and tries out the child process that D4b-3 needs.

**Tests against the Haskell compiler:**

- `repl`: scripts on a pipe; stdout, stderr and exit code must be equal byte for byte (the 23 inputs tried here are a start). Ctrl+C and Ctrl+D through a pseudo-terminal.
- `reactor`: the same requests to both servers; status, body and the headers named in section 2 must be equal. Taken out before comparing: `Date`, `Server`, how the length is sent.
- Both as parts of `e1smoke.py`, so that the gate step `fixedpoint` runs them. Then a browser.

## Not checked

Real Windows, for everything here; a browser (only curl); stopping a running evaluation with Ctrl+C; memory of the self-hosted compiler over many compiles in one process; whether
isocline builds with our flags and llvm-mingw, and its quality. All line counts of new code are estimates.

## D4b-2: the server (branch `feat/win-d4b2`, from this note and feat/win-d4c 130b738e)

**Decided by the user:** loopback by default, `--host=ADDRESS` for another address; `reactor` compiles `.fmn` too; no file watching, no live reload.

`t5_serve.c` (one file for Linux and Windows) and `Kernel/Serve.fmn`. No command uses them yet. `listen` address port, then `next` (waits for a request) and `respond` in turn; `close`
finishes the answers on their way (at most 5 s). An answer is bytes, a file, or a part of a file; `byteRange` reads a Range header.

**localhost and ::1.** Here `localhost` is ::1 first. A server on 127.0.0.1 alone is reached only when the client tries the second address after the first is refused; and when
another program has the port on ::1 alone, http://localhost:PORT shows that program. So the address `localhost` means both, 127.0.0.1 and ::1: both loopback, nothing
for the network. Without IPv6 it is 127.0.0.1 alone; a port that another program has on ::1 is an error. `127.0.0.1` still means that address alone.
**D4b-3 should take `localhost` as its default**, since it prints that name. Other names are not looked up.

**What C guarantees about the path** (the whole text is at the head of `t5_serve.c`):

- it begins with `/`, ends before the first `?` (the query is dropped), and is decoded exactly once: not again in Firmiana;
- it is valid UTF-8 and has no NUL; a wrong percent code, `%00`, a space or a `#` in the request is answered with 400.

**Not guaranteed, so for D4b-3:** `.` and `..` parts; `//`, also at the beginning (a redirect to the path `//host/` would leave the site); `\` and drives (`C:`, streams `a:b`); control
characters other than NUL; device names (`NUL` is refused when the file is opened, because it is no disk file); a dot or space at the end; hidden files. `%2F` is a `/` like any other.

**Refused in C, never seen by Firmiana:** 400 for what is not HTTP/1.x line by line (bare line feeds, a whole address, no Host in HTTP/1.1, two Hosts); 405 for other methods; 408; 431 over
16 KB; 505 for another version. Firmiana's own mistakes: no answer gives 500; a line end in a header, or a header that the server writes itself, makes `respond` fail, and another answer can be given.

**Limits:** 64 connections; 15 s for the whole head of a request; 30 s without a byte taken from an answer; 2 s for the client to close afterwards. With all 64 places taken, the oldest
connection without a request goes after 1 s. While Firmiana works (a compile), nothing is sent or read, and these times stand still. 64 clients that read slowly but steadily do block others.

**Different from Snap:** a Range whose end is behind the file is cut at the end (RFC 9110), where Snap answers 416 (read in its source); POST is 405 (Snap serves the file); always
`Connection: close` and a length.

**Test:** `firmiana-tests/t5/serve.py`, gate step `t5serve` (2 minutes): the same requests to the program `serve/ServeMain.fmn` on Linux with ASan and UBSan (187 checks) and under Wine
without (185), 0 failed. The server was broken on purpose in 11 ways: the tests see 10. The other one is a length
check that the next check covers.

**Not checked:** real Windows (also how long a browser there waits for a refused ::1), macOS, a computer without IPv6, a browser, more than 400 random requests under Wine (1500 on Linux).

## D4b-3: `reactor` in both compilers (branch `feat/win-d4b3`, from integ/dec19 f24dfb0f; binary elmficWIND4B3)

**Shape.** `Develop.Rules` (new, translated) decides every answer: which path gives what, MIME types, the index, not found, the code page,
Last-Modified and 304, one range, the Host check. `Develop.Serve` only carries requests and answers: Snap in the Haskell compiler, a twin over
`Kernel.Serve` in the self-hosted one (`kernel/Terminal/Develop/Serve.fmn`). `Develop.StaticFiles` has a twin over `t5_asset`, C arrays that
`firmiana-tools/t5/assets.py` writes when the compiler is built (elm.js is reactor/src made with `--optimize`: the Haskell compiler's bytes);
e1build, winbuild and fixedpoint link it, so `fmn` stays one file. The self-hosted compiler compiles each page in a child of its own
executable (`__reactor-page SOURCE OUT`, before the command line parser, so `-x.elm` is a file): a crash is a page with status 500, and the
server goes on. The index is made in the parent. `reactor` moved from Main to Commands; SelfMain has it.

**Both loopback addresses.** Haskell: Snap binds one address per server, so `localhost` is two `httpServe` in two threads, 127.0.0.1 and then ::1
on the port of the first (its startup hook says when each listens). No ::1: 127.0.0.1 alone; a port in use on either: both stop.
Self-hosted: `t5_serve.c` (D4b-2). Both print `Go to http://localhost:PORT ...` once they listen; a port in use is exit 1 with `--port=N+1`.

**Path rules** (Rules, both compilers): Snap's getSafePath on the decoded path (relative, no `..` part, parts joined again, so `a//b`
is `a/b`); a redirect's Location is made of the safe path, percent encoded: one `/` and a name, never `//`. On Windows only also refused
(404): `\`, `:` (drives, streams), `<>"|?*`, control characters, a dot or space at the end, device names (CON ... LPT9, also with superscript
digits, CONIN$, CONOUT$, CLOCK$, also with an extension). On Linux nothing is refused that Elm serves: `a\b`, `con`, `trail.`, `a:b.txt`,
`ctl%01.txt` are served. Hidden files are served, as in Elm.

**Different from Elm's reactor** (reactorcmds.py checks each against bin/elm0193): the address (localhost, not 0.0.0.0) and 421 for another
Host on loopback; `--host`; `.fmn` compiled and runnable in the index; the redirect's Location without the query; `+` stays a plus (Snap: a
space); ranges as RFC 9110 (an end past the file is cut, a reversed one ignored; Snap: 416), If-Range not read; 405 for methods other than GET
and HEAD; 400 for `%00`, bad UTF-8, a bad `%`, HTTP/1.1 without Host; the trailing `/` test is on the decoded path (`%2F` at the end counts);
If-Modified-Since parsed as glibc's strptime does (Elm on Windows: Data.Time); the line `Go to ...` after the bind, not before. Between the
two compilers: HEAD has a Content-Length only in the self-hosted one (Snap drops it); Snap adds `Server`, and chunks no body.

**Test.** `firmiana-tests/t5/reactorcmds.py` (265 checks, 0 failed), a part of e1smoke (`reactor`, in the step fixedpoint): the same 96 requests to both compilers
(status, body, six headers), hostile paths, Host, both addresses, port in use, a killed child, `.fmn`, `make --output=x.html` equal to the page,
SIGINT (both, and Elm: killed by the signal), and the Haskell reactor against Elm 0.19.3. Broken on purpose in 7 places of Rules: seen 5
(`..` 14 checks, relative path 6, the trailing `/` 9, Host 6, Location 2); not seen: the NUL check (both servers refuse `%00` first) and the
device names (a Windows rule). Gates: t5, t5serve, dx0 (36), fixedpoint (holds, 3 stages) pass.

**For the release notes:**
- `fmn reactor` listens on localhost only (127.0.0.1 and ::1) and answers 421 to a request that names another host (DNS rebinding).
  `--host=ADDRESS` serves on another IP address, for example `--host=0.0.0.0` for the network.
- `fmn reactor` compiles `.fmn` files like `.elm` files, and the file list offers them as programs.
- The self-hosted compiler has `reactor` too; each page is compiled in a child process.

**Not checked:** Windows (D4b-4: the Windows rules have not run anywhere), macOS, a computer without IPv6, a real browser, the Haskell
reactor on a package project, pages larger than a few hundred KB.

## D4b-4: `repl` and `reactor` of the self-hosted compiler on Windows (branch `feat/win-d4b4`, from integ/dec20 6d123fc9; binary elmficWIND4B4)

**Console input** (`firmiana-tools/t5/kernel/t5_repl_win.h`). On a console, `ReadConsoleW` in the console's own line mode: the console edits the
line (Backspace, arrows, its history), and the text comes as UTF-16 whatever the code page is (850, 1252), given on as UTF-8 with `\r\n` as
`\n`. A line that begins with Ctrl+Z (then Enter) is the end, as Ctrl+D on Linux; elsewhere Ctrl+Z is a character. A pipe: the bytes as they
are. **Ctrl+C** while reading: our handler sets an event and cancels the read (`CancelSynchronousIo`); the answer is `Interrupted` and a
`\n`, as on Linux. Windows' console ends the read by itself on Ctrl+C (what CPython's reader expects), Wine's does not, hence the cancel.
In an evaluation the parent swallows Ctrl+C (delegate_ctlc), the child ends with STATUS_CONTROL_C_EXIT, and `WinHost.endedByCtrlC` makes
that `<cancelled>` (Linux: -2, unchanged). **node** is looked up in PATH only (`t5_win_which`, as since D3): a `node.exe` in the current
folder is not taken, which Haskell's `findExecutable` (SearchPath) would do; `--interpreter` takes a whole path.

**The Windows rules come from the system:** `Rules.answer (Info.os == "mingw32")`; t5 maps it to `t5_io_os`, set by `#ifdef _WIN32`.

**Tests under Wine 11.23** (`winsmoke.py` parts `repl` and `reactor`, new files `winrepl.py`, `winreactor.py`, `wincon.c`; the step winself runs
the short form). `node.exe` is `winstand.exe` by that name: Linux's node runs the program and is killed when the stand-in ends. `wincon.exe`
makes a console of its own, sets its code page, types key presses into it (`WriteConsoleInputW`: letters, Backspace, Enter, Ctrl+Z, the key
Ctrl+C) and reads what the program wrote. `repl` 42 checks: node (PATH, not the current folder, a whole path), the 34 scripts of
replcmds.py byte for byte equal to the Linux compiler's, 5 consoles (code page 850 with é λ ü, Backspace, Ctrl+C at the prompt, in a
multi-line input and in an evaluation, `<cancelled>` with the definitions kept, Ctrl+Z). `reactor` 147 checks: reactorcmds.py's requests
equal to Linux's (or 404 by the Windows rules), 45 Windows paths, both addresses, Host, a port in use on 127.0.0.1 and ::1, Ctrl+C (C000013A). 0 failed.

**Planted faults** (in the translated `Develop/Rules.fmn`, fmn.exe rebuilt): without the device names, 1 check sees it (`/nul/` is served
as a folder, 200: Wine has no other device files). Without the NUL check: not seen (147 pass), and no HTTP test can see it: `t5_serve.c`
and Snap answer `%00` with 400 before Rules gets a path, on every system; only a direct call of `safePath` could.

**Wine is not Windows here:** after a read that Ctrl+C ended, Wine's console gives the next line to that read (one line is lost; the Wine
scripts type an empty line first, the kit does not); Ctrl+Z inside a line stops Wine's line editor; Wine turns the key Ctrl+C into the
signal only while a read waits (the evaluation case sends the signal instead; the kit presses the key); Wine has no device files for names
that are not there (`/con` is a 404 by being missing, not by the rule) and no PowerShell.
**Windows' own, by design:** reports in error pages name `src\Bad.elm`; an index lists files in the order of the folder (Elm does not sort);
`/NOTES.TXT` finds notes.txt and shows it as code (the type table knows `.txt` only, as in Elm).

**Kit** `results/wind-kit/firmiana-win-kit-WIN-D4B4-ffadfe57.zip` (run.bat): kit4.exe (windkit4.c, 101 checks: the 34 scripts through a pipe,
5 consoles with the key Ctrl+C, 58 requests, port, Ctrl+C), reactor.ps1 (Invoke-WebRequest, 9), RUN.txt (repl at a console and in Windows Terminal,
Edge, the firewall, by hand). Under Wine 99 of 101 pass; the 2 others are Wine's lost line.

**Only real Windows can show:** conhost (and Windows Terminal) ending a read on Ctrl+C by itself, no line lost, the key Ctrl+C in an
evaluation, the line history and editing keys, input in another code page typed on a real keyboard; whether the firewall asks on loopback
and with `--host=0.0.0.0`; a page in Edge; the device names as real devices; PowerShell's `Invoke-WebRequest`; SmartScreen and Defender.
**Gates** (2026-12-17, elmficWIND4B4 = a7975d76): t5 2284 cases equal, t5serve 187 + 185 Wine, dx0 36, fixedpoint 3 stages equal, replcmds 80, reactorcmds 167, winself 166; 0 failed.
