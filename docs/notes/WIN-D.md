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
| D1 (this) | files, paths, locks, processes, null device; `version`, `make` to JS and C from a filled cache | ~800 | a wrong path rule shows as another cache key or module name; a capture can deadlock |
| D2 | network: WinHTTP (no DLL to ship, system certificates and proxy) or libcurl with Schannel; unpacking packages | 250 | error texts; the proxy; needs a real Windows |
| D3 | a build without `--target` means win64; `run`, `test`; finding llvm-mingw beside `ficus.exe`; `.bat` compilers | 200 | `ficus test` writes and starts its own runner |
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
