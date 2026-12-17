# WIN-D4b: `reactor` and `repl` in the self-hosted compiler (design, 2026-12-17)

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

`HostReactor.hs` and `WasmReactor.hs` are something else: the "reactor" form of a compiled program, for the GUI host and for WASM. Both are translated already.

## 2. Server

Ficus's runtime has no HTTP server. `fic_http.h` is the client of elm/http, for WASM only. What exists is the event loop, which can watch sockets on Linux and Windows
(`fic_ffi_watch`, WIN-B).

| | Server in Ficus on the event loop | Small C server in the kernel |
|---|---|---|
| Lines | ~250 C (sockets) + ~350 Ficus (parsing, connections) | ~350 C + ~80 Ficus |
| Risk | first use of asynchronous externs inside the compiler; a public API if users are to have it | HTTP parsing in C: needs hostile input and a sanitizer run |
| Windows | WIN-B's loop, seen only under Wine | Winsock differs in about 40 lines (`WSAPoll`, `closesocket`) |

**Recommendation: the C server** (`t5_serve.c`). One thread, `poll` over at most 64 connections, so that a connection on which the browser sends nothing blocks nobody. `GET` and `HEAD`,
headers of at most 16 KB, always `Connection: close`. It hands Ficus a method, a path and three headers; Ficus answers with a status, headers, and bytes or a file. An HTTP server
for users' programs is a separate feature with its own design.

**Compile in a child process:** for an `.elm` page the server starts its own executable with a hidden command and sends what it writes. A fault of the compiler (`T5.Crash`)
cannot be caught in Ficus and would end the server. Many compiles in one process are also untested: cells and memory. A child costs little: `make` with everything cached takes 33 ms
in total, and `Develop.hs` reads the caches again for every request anyway.

**Must stay as it is** (seen with curl): `/sub` goes to `/sub/` with 302; `Last-Modified` with 304; one `Range` with 206; 404 for `..`; an unknown type is shown as code;
the page of `A.elm` equals `make --output=a.html` byte for byte; compile errors are a page with status 200.

**Two things to decide:**

- The server listens on 0.0.0.0, as Elm's does. Everybody in the network can read the project's folder, hidden files included. I recommend 127.0.0.1. On Windows that should also
  avoid the firewall's question (not checked).
- Only `.elm` is compiled: `F.fic` is shown as source, and the file list does not offer it as a program. This is a gap in our Haskell compiler too; about 5 lines.

**Static files:** four files (70 KB) and the front end, compiled from `reactor/src` (197 KB). A script writes them as C arrays into the build folder, the front end made with the compiler that
builds stage 1. Nothing generated is committed, and `ficus` stays one file.

## 3. File watching

The Haskell reactor promises the page **nothing**: no socket, no script that asks for changes, and `_elm/waiting.gif` gives 404. A reload compiles again; that is all.

**Recommendation: none in D4b.** If live reload is wanted later, for both compilers:

| | Lines | Remarks |
|---|---|---|
| inotify and ReadDirectoryChangesW | ~350 | two systems, macOS a third; editors that replace files; nothing on network folders |
| Polling modification times | ~80 | the project's source files every 500 ms; one code for all systems |

Then polling, with server-sent events instead of web sockets: an ordinary HTTP answer that stays open.

## 4. repl

**How expressions run:** the state is only source text: the imports, types and definitions so far. Each input becomes a whole module `Elm_Repl`, compiled to JavaScript and piped into a new `node`.
So it needs node (or `nodejs`, or `--interpreter`). The C backend would remove node but need a C compiler, be slower for each line (not measured), and its `Debug.toString` has no colours.
**Keep node.** Generating C can come later behind an option.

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

readline (GPL) and libedit (no Windows) are out; both from memory, not checked.

**Recommendation: plain lines first, then isocline** if the testers ask for it. It is compiled in like our other C, and nobody but its author has to maintain an editor.

**Each evaluation in a child process**, as in the server: the parent keeps the state and reads lines; the child compiles and runs node, and its exit code says whether the new state counts.
A fault of the compiler then loses one input instead of the session, and Ctrl+C ends the child.

**To know:** the repl is plain Elm. `import Vector` fails even outside a project, and the first line says "Elm 0.19.3". Ficus syntax is a small change to `Build.fromRepl`
(the parser has the switch), but a decision for both compilers.

## 5. What the first release could leave out

| Left out | What users miss | Advice |
|---|---|---|
| `repl` | Elm's guide and books begin with it | keep, with plain lines |
| Editing and history on Linux | the arrow keys | leave out |
| `reactor` | the file list, the page of packages, errors in the browser. Instead: `make --output=x.html` and open the file | keep; leave out first if time is short |
| Live reload | nothing: it never existed | leave out |
| `Range` | jumping in videos | keep, ~30 lines |

On Linux nobody loses anything as long as the release there is the Haskell compiler. These gaps matter for Windows.

## 6. Slices

| Slice | Content | Lines | Risk |
|---|---|---|---|
| D4b-1 `repl` | `ReplInput.hs` (Haskeline) with a kernel twin; `Repl.hs` without `InputT` and `StateT`; the evaluating child; Ctrl+C | 350 + 150 tests | the Haskell repl changes too: Haskeline has to work from plain IO (`System.Console.Haskeline.IO`, not tried) |
| D4b-2 server | `t5_serve.c`, Linux and Windows; tests with hostile requests, ASan | 430 + 150 | parsing; connections that stay open |
| D4b-3 `reactor` | the rules of `Develop.hs` in a module without Snap, used by both compilers; static files; the compiling child | 350 + 200 | a difference from Snap in paths or headers |
| D4b-4 Windows | `winself` cases, then the kit: console input, Ctrl+C, firewall, `\` and drives in URLs | 100 + 100 | Wine's console is not Windows' |
| later | isocline (~150 to connect it); live reload (~80) | | |

**Order:** 1, 2, 3, 4. D4b-1 is useful alone, and tries out the child process that D4b-3 needs.

**Tests against the Haskell compiler:**

- `repl`: scripts on a pipe; stdout, stderr and exit code must be equal byte for byte (the 23 inputs tried here are a start). Ctrl+C and Ctrl+D through a pseudo-terminal.
- `reactor`: the same requests to both servers; status, body and the headers named in section 2 must be equal. Taken out before comparing: `Date`, `Server`, how the length is sent.
- Both as parts of `e1smoke.py`, so that the gate step `fixedpoint` runs them. Then a browser: file list, a program, an error page.

## Not checked

Real Windows, for everything here; a browser (only curl); stopping a running evaluation with Ctrl+C; memory of the self-hosted compiler over many compiles in one process; whether
isocline builds with our flags and llvm-mingw, and its quality. All line counts of new code are estimates.
