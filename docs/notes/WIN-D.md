# WIN-D: `ficus` itself on Windows (2026-12-16)

Branch `feat/win-d` from feat/win-c cc81fae8. Way: the self-hosted compiler (T5), cross-built on Linux. Its C is one file for every
target, so stage 1 gives it; `ficus-tests/t5/winbuild.py` compiles it and `ficus-tools/t5/kernel/*.c` with llvm-mingw.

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
| D3 (done, below) | a build without `--target` means win64; `run`, `test`; finding llvm-mingw beside `ficus.exe`; `.bat` compilers | 330 | `ficus test` writes and starts its own runner |
| D4 | the other commands (`reactor`, `gui`, `repl`): first the port must have them on Linux | open | large, not Windows work |
| D5 | a kit for real Windows with `ficus.exe`, a filled cache, checks like WIN-C's; signing, the archive | 200 | virus scanners, SmartScreen |

## D1: decisions

- **Windows code in its own files.** `t5_win.h`, `t5_win_fs.c` (over WIN-C's `fic_win_fs.h`: long paths, UTF-8, the same errors as Linux),
  `t5_win_proc.c` (locks, real path, links, home folder, processes). `t5_io.c` chooses between them and POSIX.
- **Paths:** `ficus-tools/t5/windows/T5/FilePath.fic` replaces the module of `lib/` in the Windows build only, so the Linux C does not
  change by it. It is `System.FilePath.Windows` of filepath 1.5.4, checked against it. Both separators are read, `\` is written.
- **Home folder:** `%APPDATA%\ficus`, as Haskell's `getAppUserDataDirectory` (Elm: `%APPDATA%\elm`). `ELM_HOME` and `FICUS_HOME` go first.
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
260 characters. `--output=NAME.exe` and the `.bat` rule have not run inside `ficus.exe` (D3).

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

Under Wine: `winsmoke.py`, 106 checks (`ficus.exe` with -O1): 40 requests equal to libcurl's, bad certificates refused, an empty cache filled from a site on this
computer (`winnet.py`) with elm/json and elm/html, output and package files equal to Linux, 6 hostile archives refused. By hand: the same from
package.elm-lang.org. Gate step `winself` (75 checks, `ficus.exe` with -O0): 153 s with the stage 1 of `fixedpoint` from the same run, about 6 minutes more without it.

**Not seen on real Windows:** which text a bad certificate gives (Wine: "SSL connect error"); a proxy with a login for HTTPS (Wine cannot); the
proxy from Windows' settings. A refused archive is reported like other failures of writing a package: as an internal error, with the reason.

**Kit:** `ficus-tests/t5/windkit.py` (results/wind-kit): `ficus.exe`, a filled cache, no network, 48 checks.

## D3: decisions (branch `feat/win-d3`)

- **Target:** on Windows an executable (`--output=NAME`, `NAME.exe`, or a Cli.program without `--output`) is a Windows program, NAME.exe.
  `--target=native` means the same there; without `--output` it keeps its other meaning (Elm's JavaScript page for a page). Linux is unchanged.
- **The C compiler:** `--cc`, `FICUS_CC`, `CC`, then `<bin>\..\share\ficus\llvm-mingw` beside `ficus.exe`, then PATH (`x86_64-w64-mingw32-clang`, `clang`, `gcc`).
  One of the first three is the only candidate when it is given, and the folder beside `ficus.exe` is too when it exists: a wrong one is reported and
  not replaced by another. The full path is started. A command that names a file is one word (`C:\Program Files\..`); quotes work too.
- **`.bat`, `.cmd`:** work; an argument with one of `" % ! & | < > ^` is refused before anything is started, with the argument and the way out.
- **`run` and `test`** are now in the self-hosted compiler, on Linux too. `terminal/src/CommandIO.hs` has what t5 cannot translate (duplicated handles, the time,
  text with an encoding); `kernel/Terminal/CommandIO.fic` is its twin. `run` gives all 32 bits of the exit code of a crash; Haskell's and the runtime's `exit` keep 8.
- The rules are in `terminal/src/WinHost.hs`, and `onWindows` guards each.
