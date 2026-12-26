# WIN-A: `make --target=win64` (2026-12-14)

Branch `feat/win-a` from ficus 74d0911a. RW6 to RW8 of GUI-W-DESIGN section 11. Code: `terminal/src/Win64.hs`, hooks in
`Make.hs` and `GuiApp.hs`. Gate step `win` (`firmiana-tests/win/step.py`, 44 cases, SKIP without Wine or llvm-mingw). Checked
under Wine 11.23 only. Kit: 52 of 52 at the base and after (its four Firmiana programs are now built by `--target=win64`).

## Use

    fmn make src/Main.fmn --output=app --target=win64          # app.exe (--output=app.exe is the same)
    fmn make src/Main.fmn --output=app.gui --target=win64      # native app.exe: needs the GUI stream's library
    fmn make src/Main.fmn --output=app.gui --target=win64-wasm # app.exe: the WASM page on gui-host.exe

Without `--output`, a `Cli.program` gives `Main.exe`; any other program is refused. `NAME.exe` without `--target=win64` is
refused. `--target=win64-wasm` is a WIN-A choice (rev 804 needs a way to ask for the packed page); change it if wanted.

## Compiler and recipe

- Lookup: `--cc`, else `FIRMIANA_CC` (either is then the only candidate), else `x86_64-w64-mingw32-clang` on PATH, on a Windows
  host also `clang`, `gcc`. A preprocessor probe requires `__MINGW64__`, x86-64 and `_UCRT`. Otherwise one message names
  llvm-mingw 20261202 and its release page. `CC` is not used.
- `-static`, `-fstack-protector-strong`, `-mguard=cf`, `--dynamicbase`, `--high-entropy-va`, `--nxcompat`; a flag the
  compiler refuses (gcc: CFG) is left out with a note. FORTIFY is not added. `-mwindows` for a `.gui`.
- A manifest compiled by `windres` (required): UTF-8 code page, long paths, Windows 10, `asInvoker`; a `.gui` also gets
  per-monitor DPI and common controls 6, as `gui-host/src/w32/fmngui.manifest`.

## For the GUI stream

Looked up for any build host, missing ones named in the error:

- `<bin>/../share/firmiana/gui-native-win64/`: `libfmngui.a`, `fmn_host.h`, `link.txt` (`{dir}` rule unchanged)
- `<bin>/../share/firmiana/gui-host.exe`

What the compiler assumes: it passes `-static -mwindows`, the hardening flags and the manifest itself, so neither
`libfmngui.a` nor `link.txt` may carry a manifest resource; `link.txt` names the libraries (and `-lssp` if the library uses
FORTIFY); the library provides `main`; the compiler writes the payload itself (the linked program cannot run on Linux), so the
program's `pack` is not used. A signed `gui-host.exe` loses its signature when packed (PAYLOAD.md), with a note.

The native recipe was run with a stand-in library (only a `main`): the program's reactor unit compiles, links and is packed.
One change was needed: no `readlink` under `_WIN32` in `runtime/fmn_host_rx.c` (zone name empty).

## What does not build yet

Nothing known since WIN-C (WIN-C.md): `FileSystem` did not build at this commit. Programs with any `extern`, `Concurrent.spawn`, stdin, incoming ports and async externs
did not build at this commit and do since WIN-B (WIN-B.md).

Also: `pkg-config` settings run the build host's `pkg-config`; Wine does not enforce CFG.

## Linux

No generated C changes. The only runtime change is inside `#ifndef _WIN32` in the native GUI reactor.
