# WIN-D: `fmn` itself on Windows (2026-12-16)

Branch `feat/win-d` from feat/win-c cc81fae8. Way: the self-hosted compiler (T5), cross-built on Linux. Its C is one file for every
target, so stage 1 gives it; `firmiana-tests/t5/winbuild.py` compiles it and `firmiana-tools/t5/kernel/*.c` with llvm-mingw.

## What stopped the cross build

| What | Where | Slice |
|---|---|---|
| `curl/curl.h`: no libcurl for Windows | `t5_http.c` | D2 (D1: a fetch fails with a message) |
| `zlib.h` | `t5_http.c`, `t5_zlib.c` | D1: zlib 1.3.1 from Cabal's download cache |
| `memmem` | `t5_text.c` | D1 |
| `mkdir` with two arguments | `t5_http.c`, zip | D2 |

Then it would link, but not work: 9 functions of `t5_io.c` answer "not written for Windows yet" (locks, real path, links, home
folder, processes), files have no long paths, and `T5.FilePath` knows only `/`.

## Slices

| Slice | Content | Lines | Risk |
|---|---|---|---|
| D1 (done) | files, paths, locks, processes, null device; `version`, `make` to JS and C from a filled cache | ~800 | a wrong path rule shows as another cache key or module name; a capture can deadlock |
| D2 (done, below) | network; unpacking packages; the search for programs | 480 | error texts; the proxy; needs a real Windows |
| D3 (done, below) | a build without `--target` means win64; `run`, `test`; finding llvm-mingw beside `fmn.exe`; `.bat` compilers | 330 | `fmn test` writes and starts its own runner |
| D4a (done, below) | `install`, `diff`, `bump`, `gui` in the self-hosted compiler, on Linux | 120 | a difference from the Haskell compiler |
| D4c (done, below) | `gui` on Windows; the lock of `diff` | 60 | a Windows host that needs files not here |
| D4b1 (done, below) | `repl` in the self-hosted compiler, on Linux, with plain lines | 450 | the Haskell repl must not lose anything |
| D4b | `reactor`, `publish`; `repl` with an editor, on Windows (docs/notes/WIN-D4B.md: design, slices, the server of D4b-2) | open | `reactor` needs a web server, `repl` a line editor and the Windows console |
| D5 | a kit for real Windows with `fmn.exe`, a filled cache, checks like WIN-C's; signing, the archive | 200 | virus scanners, SmartScreen |

## D1: decisions

- **Windows code in its own files.** `t5_win.h`, `t5_win_fs.c` (over WIN-C's `fmn_win_fs.h`: long paths, UTF-8, the same errors as Linux),
  `t5_win_proc.c` (locks, real path, links, home folder, processes). `t5_io.c` chooses between them and POSIX.
- **Paths:** `firmiana-tools/t5/windows/T5/FilePath.fmn` replaces the module of `lib/` in the Windows build only, so the Linux C does not
  change by it. It is `System.FilePath.Windows` of filepath 1.5.4, checked against it. Both separators are read, `\` is written.
- **Home folder:** `%APPDATA%\firmiana`, as Haskell's `getAppUserDataDirectory` (Elm: `%APPDATA%\elm`). `ELM_HOME` and `FIRMIANA_HOME` go first.
- **Processes:** `CreateProcessW` with the quoting that the C runtime undoes. A child inherits its three streams and nothing else. Captured
  streams are read by a thread each while the input is written, so nobody waits for the other. `\r\n` in them becomes `\n`, as in Haskell.
  `.bat` and `.cmd` are refused when an argument has a character that `cmd.exe` would interpret.
- **Null device:** `NUL` for opening; `--output=/dev/null` stays a name on both systems.

## D1: result

`winsmoke.py` under Wine 11.23: `version`; hello and five suite programs to `.js` and `.c` in three ways (nothing compiled yet, from the caches,
a folder with a space and letters that are not ASCII with the package home in a path of over 260 characters); 8 failing programs; the
layer alone (`wintest.c`, 24 checks). `winpaths.py`: 841488 results, 0 differ from Haskell's. Linux: `check.py`, `e1smoke.py` 0 failed.

**Not seen on real Windows.** Wine differs in: the real path keeps the case it was asked with (so a module imported with the wrong case is
tested only there); who inherits which handle; a child on a console with Ctrl+C. The current directory itself cannot be longer than about
260 characters. `--output=NAME.exe` and the `.bat` rule have not run inside `fmn.exe` (D3).

## D2: decisions (branch `feat/win-d2`)

- **Programs are searched in PATH only**, its absolute folders (`t5_win_which`, used by `findExecutable` and by the launcher), and started by their
  full path; `.exe` is added unless the name ends with .exe, .com, .bat or .cmd. `CreateProcessW` and `SearchPathW` look in the program's folder and
  the current one first: a `clang.exe` in a project was run. The Haskell sources have the fault on Windows too, twice: `directory`'s
  `findExecutable` calls `SearchPath`, and `process` calls `CreateProcess(NULL, ..)`.
- **WinHTTP, not libcurl** (`t5_win_http.c`): nothing to ship or to update for security, Windows' own certificate store and proxy settings
  (also automatic ones). Certificates are always checked: no option turns it off. `http_proxy`, `https_proxy`, `all_proxy` and `no_proxy` go first,
  as on Linux; only `http://` proxies. The texts are libcurl's. `t5_http.c` keeps the redirects for both systems (`t5_http.h` is between them).
- **Packages** (`t5_win_zip.c`): an archive is refused as a whole, before anything is written, when a file that would be written has an absolute path, a
  drive, `..`, `:`, `\`, a device name, a character that Windows forbids, a dot or space at the end of a name, or is a link out of the package.
  Linux is unchanged: it skips `..` and absolute paths. A module named `Aux` or `Con` cannot be installed on Windows.

## D2: result

Under Wine: `winsmoke.py`, 106 checks (`fmn.exe` with -O1): 40 requests equal to libcurl's, bad certificates refused, an empty cache filled from a site on this
computer (`winnet.py`) with elm/json and elm/html, output and package files equal to Linux, 6 hostile archives refused. By hand: the same from
package.elm-lang.org. Gate step `winself` (75 checks, `fmn.exe` with -O0): 153 s with the stage 1 of `fixedpoint` from the same run, about 6 minutes more without it.

**Not seen on real Windows:** which text a bad certificate gives (Wine: "SSL connect error"); a proxy with a login for HTTPS (Wine cannot); the
proxy from Windows' settings. A refused archive is reported like other failures of writing a package: as an internal error, with the reason.

**Kit:** `firmiana-tests/t5/windkit.py` (results/wind-kit): `fmn.exe`, a filled cache, no network, 48 checks.

## D3: decisions (branch `feat/win-d3`)

- **Target:** on Windows an executable (`--output=NAME`, `NAME.exe`, or a Cli.program without `--output`) is a Windows program, NAME.exe.
  `--target=native` means the same there; without `--output` it keeps its other meaning (Elm's JavaScript page for a page). Linux is unchanged.
- **The C compiler:** `--cc`, `FIRMIANA_CC`, `CC`, then `<bin>\..\share\firmiana\llvm-mingw` beside `fmn.exe`, then PATH (`x86_64-w64-mingw32-clang`, `clang`, `gcc`).
  One of the first three is the only candidate when it is given, and the folder beside `fmn.exe` is too when it exists: a wrong one is reported and
  not replaced by another. The full path is started. A command that names a file is one word (`C:\Program Files\..`); quotes work too.
- **`.bat`, `.cmd`:** work; an argument with one of `" % ! & | < > ^` is refused before anything is started, with the argument and the way out.
- **`run` and `test`** are now in the self-hosted compiler, on Linux too. `terminal/src/CommandIO.hs` has what t5 cannot translate (duplicated handles, the time,
  text with an encoding); `kernel/Terminal/CommandIO.fmn` is its twin. `run` gives all 32 bits of the exit code of a crash; Haskell's and the runtime's `exit` keep 8.
- The rules are in `terminal/src/WinHost.hs`, and `onWindows` guards each.

## D3: result

Under Wine 11.23, `fmn.exe` with -O1 and the llvm-mingw that runs on Windows (`winsmoke.py --only native`, `winnative.py`): the names of the output; the order of
the compilers, and that none in the project's folder starts; a `.bat` compiler; `run` (arguments, standard input, output, exit code as on Linux) and `test`,
also in folders with a space and letters that are not ASCII; a C shim; the exit code of a crash; Ctrl+C during `run`, after which nothing is left in the temporary folder.
Linux: `e1smoke.py --only run,init`, the self-hosted compiler against Haskell's, 0 differ.

- **Paths over 260 characters** work with clang for the C file, the module and the output. The project's folder itself cannot be longer than about 260: that is Windows' limit
  for a current directory.
- **A `%` in the path** does not work: clang, lld and llvm-windres replace it in the names of their temporary files, on Linux too. The report says so.
- **Found on the way:** the self-hosted compiler refused every field of `c-ffi` in elm.json, on Linux too: t5 gave `elem` on byte strings the structural comparison, which compares
  slices and not bytes. Two lines in `t5-names.tsv`; `e1smoke.py` has the case.
- **The gate step `winself`** has a small native set: one name, PATH, no compiler, `.bat` refused, `run`, `test`, a shim, Ctrl+C. The rest is in
  `winself.py --full`, by hand after a change to the Windows layer, `Win64.hs` or `WinHost.hs`. 75 checks in 343 s with the stage 1 of `fixedpoint` (all of them, with -O0: 621 s); each TLS request waits 10 s in this Wine.

**Not seen on real Windows:** Ctrl+C on its console, Defender and SmartScreen with programs just built, a path over 260 characters with its file system, and
`run.bat`'s unpacking (Wine has no `tar.exe`). **Kit:** `windkit.py`, 61 checks, 0 failed under Wine; the zip of llvm-mingw goes beside `run.bat` or stays in Downloads.

## D4a: decisions (branch `feat/win-d4a`)

- **What was missing** for the four commands: `execHost` of GuiCmd.hs and the two parsers of Terminal/Helpers.hs (a package, a version), nothing else; `Http`, `Deps.*`, `GuiApp` were translated already.
  `execHost` is now `terminal/src/ExecHost.hs`, with `kernel/Terminal/ExecHost.fmn` and `t5_io_exec` as its twin. The parsers ran IO inside a pure function
  (`unsafePerformIO`), which Firmiana has no way to say: they are `Elm.Package.fromChars` and `Elm.Version.fromChars` now, for both compilers; equal to the old ones on 993273 texts.
- **One text:** the descriptions are in `Commands.hs`. `selfOutro` names only what is missing: `repl`, `reactor`, `publish`.
- **Test:** `firmiana-tests/t5/pkgcmds.py`, 85 cases: exit code, stdout, stderr, files, and what was asked of the package site, which is `winnet.py` on this computer. It is a part
  (`commands`) of `e1smoke.py`, so the gate step `fixedpoint` runs it; `guicmd/run.py` and `guiapp/run.py` pass with the self-hosted compiler as `--elm` too.

## D4a: result

Linux: 85 cases equal. Two things differ and are taken out before the comparison: the HTTP library's words when there is no connection (D2), and the last line of an exception
that nobody catches (GHC prints the program's name without its folder, then a backtrace), as at the end of the input in `install`.

**A fault of both compilers, and of Elm 0.19.3:** `diff` in a package that was never built (no elm-stuff) waits for ever. `Diff.withEnv` holds the lock of the package home while
`Details.load` asks for it again. `bump` gives it back first. Not changed here; the cases of `diff` run `make` first.

`fmn.exe` under Wine: `install`, `diff` and `bump` as on Linux (the words of the reports; the paths in them have `\`), `gui --help`, the check of the services. The gate step `winself` has ten cases
of them (87 checks in all); the rest by hand: `winsmoke.py --only commands`. **Does not work on Windows:**

- `gui run` and `gui pack`: they look for `gui-host`, not `gui-host.exe`; with the host there they end with "execv: unsupported operation (not written for Windows yet)", exit code 1.
- `make --output=NAME.gui` without `--target` wants the Linux library (`share\firmiana\gui-native`) and its report speaks of Linux: on Windows it should mean `--target=win64`, as for other programs (D3).
- Not tried there: an app made with `--target=win64` or `win64-wasm` by `fmn.exe`; it needs the host's files for Windows (and a wasi-sdk).

## D4c: decisions (branch `feat/win-d4c`)

- **`diff`:** `Diff.withEnv` read the registry under the lock of the package home and kept it while the task ran; the task builds (`Details.load`), which asks for the lock again,
  so a package that was never built waited for ever (also in Elm 0.19.3). The lock is given back after the registry is read, as `Bump.getEnv` does; each read of docs
  takes it again (`R.withRegistryLock`). The writer, which is the proof that the lock is held, is no longer in `Env`. Output as before. The cases of pkgcmds.py have two
  without `elm-stuff`, with a time limit of 240 s.
- **`gui run`, `gui pack` on Windows:** `ExecHost.execHost` starts `gui-host.exe` as a child (`System.Process`, as `fmn run`): the same three handles, `delegate_ctlc`, then it ends with the
  host's exit code through `CommandIO.exitAsProgram` (all 32 bits). Linux keeps execv. The twin `Terminal/ExecHost.fmn` uses `Kernel.IO.withCreateProcess` for it (the code of D1 and D3, no second one);
  `t5_io_exec` stays what it was (Windows: "not written for Windows yet") and is not called there. A missing host is `NO GUI HOST FOR WINDOWS` with the path of `gui-host.exe`.
- **`make --output=NAME.gui` on Windows** without `--target` means `--target=win64` (`Win64.hostTarget`, as for other programs); an explicit `--target` is kept, so `--target=wasm` is still the WebAssembly page on
  the Linux host's file name, and `--target=native` is not mapped. The reports name Windows files (`gui-native-win64`, `gui-host.exe`). Linux unchanged.

## D4c: result

Linux: pkgcmds.py 24 diff checks with the new cases; gui-cmd 32, guiapp 80, dx0 36, t5 equal. Under Wine 11.23, `fmn.exe` (winself, 105 checks): a fake `gui-host.exe` (wingui.py) gets arguments with
spaces, quotes, a trailing backslash, an empty one, tabs and letters that are not ASCII exactly as the Linux compiler gives them to its shell script; standard input, stderr, the exit code (69, 3000000000, a crash 0xC0000005 as
-1073741819 in cmd.exe), Ctrl+C (C000013A), a missing host, a host that is no program, `make --output=x.gui` without `--target` (= win64) and with `--target=wasm`.

**With the host's files of `gui-host-w4/dist`** (`winsmoke.py --only gui --real DIR`, by hand; the files are linked into a test folder, not copied): `--target=win64` and no `--target` write an app (MZ file, 1.1 MB) that starts and
says that it needs the Edge WebView2 Runtime (Wine has none); `gui pack` writes an app with the page in it; `gui run` starts the real host, which says the same and keeps its window loop (the test ends it after 25 s).
**Missing:** `--target=win64-wasm` stops at the WebAssembly compile: it needs a wasi-sdk that runs on Windows (`\opt\wasi-sdk` is the Linux one here), and the reports say so. Not seen: a window on real Windows,
the WebView2 runtime, a packed app that shows its page.

## D4b1: decisions (branch `feat/win-d4b1`, from feat/win-d4c 130b738e; design: docs/notes/WIN-D4B.md on design/win-d4b, section 4)

- **Line input behind a module:** `ReplInput.hs` (Haskell compiler) with the twin `firmiana-tools/t5/kernel/Terminal/ReplInput.fmn` (self-hosted, in `isKernel`). `Repl.hs` has no `InputT` and no `StateT` any more:
  `loop` is plain `IO`, the words that Tab completes are handed over with `setCompletions` (a list in the order of the old `foldrWithKey` chain), `readLine` / `readLineWith` answer `Typed`, `EndOfInput` or `Interrupted`,
  `cancellable` is Ctrl+C in an evaluation. The compiler's rules (state, `categorize`, the module that an input makes) are in `Repl.hs`; the compile and the interpreter, the root and `getInterpreter` are in `ReplEval.hs`.
- **Point 2 (the condition): `System.Console.Haskeline.IO` was enough.** `initializeInput` starts the worker thread that runs `InputT`; each read is one `queryInput` with `withInterrupt (handleInterrupt ...)` inside, so the thread that reads
  gets the `Interrupt`, and the history file is written when `closeInput` ends the worker. Seen on a pseudo-terminal (`firmiana-tests/repl/replpty.py`, 21 checks, first written and run on `elmficWIND4C`): history file, three times Up,
  Left and insert, Tab on `:ex` and on a name of the session and on a type's name (no constructors), prefilled `f ` after an annotation, multi-line, Ctrl+C at the prompt, in a multi-line input and in a running evaluation (`<cancelled>`, state kept),
  Ctrl+D at the prompt (exit 0) and in a multi-line input (drops it). The same 21 on the new build. A trap of the test, not of the repl: `timeout` in front of the program catches Ctrl+C and sends it on, so the repl gets two.
  In an evaluation nothing is installed, so GHC's `UserInterrupt` goes to the main thread (`cancellable` catches it); the output is the same.
- **Plain lines (self-hosted):** `t5_repl.c` reads fd 0 itself (the runtime's `fmn_stdin.h` starts a read again after a signal). While it waits, SIGINT is caught without SA_RESTART: the read ends, the handler has written `\n`, the answer is
  `Interrupted` (the terminal has dropped what was typed), the next prompt is `> `. The prompt is written by the twin. No history file, arrow keys, completion or prefilled text: the user types the whole line, the terminal edits it
  (`rlwrap` on Linux). A last line without `\n` is a line; on Windows no Ctrl+C yet (D4b-4).
- **Evaluation in a child (self-hosted only):** `ReplInput.childEval` is False in Haskell, True in the twin. `ReplEval.inChild` writes the source to a temporary file and starts `<own executable> __repl-eval INTERPRETER 0|1 NAME|- FILE`
  (hidden: `SelfMain` takes it before `Terminal.app`) with `delegate_ctlc`, so Ctrl+C is for the child (and node), not for the session. The exit code decides: 0 the new state counts; -2 (SIGINT) prints `<cancelled>`; anything else (compile error, the
  program failed, a fault, SIGSEGV) keeps the old state. Both compilers write the JavaScript to a temporary file and give it to the interpreter as its standard input (`UseHandle`; a pipe to a child (`CreatePipe`) is not in the translated compiler): the same text for node.
- **Point 4, Firmiana syntax in the repl (no code):** the repl already reads in the parser's *Firmiana mode* (the Elm mode of `Parse.ElmStrict` is not set; `1_000` gives 1000, `0b101` 5, in `elmficWIND4C` too). What is off is the `fmn` flag of `Parse.Module.fromByteStringFmn`: `extern` declarations and the range operator `..`
  (`Parse.RangeSugar`; a repl input `[1..3]` waits for more lines today). Reserved words: none are new, the set of 14 in `Parse.Variable.keywordSet` is Elm's. Contextual: `extern` (start of a declaration and a `"` on its line; then `task`, `async`), `derive` (start of a line
  in the `where` block of a type; that block is Firmiana-mode already). **Elm inputs that would change meaning with `fmn` on:** none valid that I found: `..` in an expression is an error in Elm (`1..2`, `[1..3]`); the one that is valid Elm and would be read as an extern is a function named
  `extern` whose first argument is a string pattern (`extern "a" = 1`). `categorize` calls `PE.expression` and `PD.declaration` directly, so the switch is one `P.setModes` with the bit of `RangeSugar.withFirmiana` there, and `fromRepl`'s `fromByteStringFmn`. Not run.

## D4b1: result

Binary `elmficWIND4B1` (58673411); the self-hosted compiler of that commit by `e1build.py` (translate: `Repl` 42 declarations and `ReplEval` 13, 0 UNMAPPED, 0 PENDING; C 73 MB; `firmiana-e1` 26 MB).

- **Pseudo-terminal, `replpty.py --mode full`** (the Haskell repl): 21 checks, first run on `elmficWIND4C` (before any change), then on `elmficWIND4B1`: all ok on both. `--mode plain` (what both compilers share: multi-line, Ctrl+C at the prompt, in a multi-line input and in a running
  evaluation, Ctrl+D at the prompt and in a multi-line input, one ELM_HOME warning): 12 checks, ok for the Haskell and the self-hosted compiler.
- **`replcmds.py`** (a part of `e1smoke.py`, so the step `fixedpoint` runs it; also `e1smoke.py --only repl`): 40 checks, 0 failed: 34 scripts on a pipe (the 23 kinds of input of the design note, a compile error, a type error, a syntax error, a runtime crash, a crash in a definition,
  an input that is not complete at the end of the pipe, a last line without `\n`, `\r\n`, the legacy backslash, `:reset`, `:exit`, `:quit`, `:help`, `--no-colors`, `--interpreter` with a missing program) with exit code, stdout and stderr byte for byte equal to the Haskell compiler's;
  3 for the self-hosted compiler only (an interpreter that kills the child with SIGSEGV: the session goes on and keeps the state; the hidden command with wrong arguments exits 2; an interpreter that fails); the 3 terminal runs above. The Haskell compiler's own 34 scripts are equal to `elmficWIND4C`'s.
  Each compiler has its own copy of `elm-home-difftest` as ELM_HOME; the repl wrote nothing in `~/.firmiana` or `~/.elm`.
- **Found while testing:** (1) the program that is tried must not run under `timeout`: it catches Ctrl+C and sends it on, so the repl gets two. (2) The translated program has threads and the signal can go to any: a `read` is not ended by EINTR; `t5_repl.c` has a pipe that the handler writes to and `poll` waits on.
  (3) Each child said "ELM_HOME is deprecated" again on a terminal: the parent sets FIRMIANA_HOME to the same folder for its children. (4) After Ctrl+D the terminal has no newline: the C adds it on a terminal (Haskeline's ESC E).
- Gates: dx0 36 checks, 0 failed; t5 all equal (4 modules, 23 functions, 2284 cases, 23 checks of programs). `fixedpoint` is left to the post job.
- **Not checked:** Windows (the `t5_repl.c` Windows part compiles with llvm-mingw `-fsyntax-only`, no run; Ctrl+C there is open: D4b-4); `fixedpoint` (a third stage that must build itself with the repl in it); a long session (memory over many inputs: each input is a new process, so none of the parent's);
  how much slower each input is than in-process (not measured); a terminal other than the pty of the tests; non-UTF-8 input on the plain reader (Haskeline decodes with the locale); `rlwrap` in front of the self-hosted repl; the history file for the self-hosted repl (none).

## REPL-FMN: Firmiana syntax in the repl (branch `feat/repl-fic`, from integ/dec19; both compilers)

- **Ranges** `a .. b` and `a .. step .. b` work as in a `.fmn` file: `categorize` and `Parse.fromByteStringRepl` turn the range mode on.
  `[a .. b]` is no form of a `.fmn` file: it is complete on one line and gets the same report, RANGE IN A LIST (ITER design R2: no list syntax).
- **`extern` stays off**, so `extern "a" = 1` keeps its Elm meaning. To have it, the repl would need: the `fmn` flag for declarations; an
  input kind for `extern` in `categorize` (name, lines, completion); and, the hard part, C: the repl evaluates JavaScript with node, so
  an extern would need a JavaScript body or a C build of each input.
- **`import Vector` failed** for two reasons: only `make` wrote the overlay directory (`elm-stuff/firmiana-overlay-js`), and `makeEnv` adds it
  to an application only, while the repl's own project is a package. The repl now writes it (`Make.writeJsOverlays`) and `fromRepl` adds it.
- **The input is compiled as `make` to JavaScript does** (`Compile.compileJs`; plain Elm gets what `compile` gives): without it `1 .. 3`
  gave "step is not a function". An inferred constrained definition shows its type, not the `$where` scheme.
- **Tests:** replcmds.py parts `fmn` (13 cases, in the repl's own directory and in a project) and `elm` (14 plain inputs against bin/elm0193).

**Release note:** `fmn repl` now accepts ranges (`1 .. 10`, `10 .. -2 .. 0`) and Firmiana's own modules (`import Vector`, `import Iter`).
