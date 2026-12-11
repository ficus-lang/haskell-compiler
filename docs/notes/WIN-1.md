# WIN-1: Ficus programs on Windows x86-64, cross-built on Linux (2026-12-10)

Branch `feat/win1` from ficus 47a468e6. Compiler `bin/elmficWIN1`. Toolchain: llvm-mingw 20261202 (LLVM 23.1.7, UCRT) in
`FiccusDevel/tools/llvm-mingw-20261202/`, from
https://github.com/mstorsjo/llvm-mingw/releases/download/20261202/llvm-mingw-20261202-ucrt-ubuntu-22.04-x86_64.tar.xz
(sha256 `a6e2251b0e80035795726afe6b8f5be7c095826ff28434188ce18c4b82f0802b`). Windows runs so far are under Wine 11.23 only.

## Answer

Yes for console programs that use neither the event loop (stdin, ports input, async externs) nor `FileSystem`. Those two do
not compile for Windows yet.

    ficus make src/Main.fic --output=app --cc=.../llvm-mingw-20261202/bin/x86_64-w64-mingw32-clang      # writes app.exe

(`ficus` reports the name `app`; clang adds `.exe`.) The exe imports only the Universal CRT and KERNEL32.

## Results (Wine)

| Test | Result |
|---|---|
| 16 suite programs, `--rc` and `--no-rc` | 32 build; 30 run, byte-equal to the goldens and to Linux (nbody, fannkuch `--no-rc` need over 4 GiB) |
| `runtime/test.sh`'s 18 C tests | 18 build and run, byte-equal |
| IO and effects test programs (86) | 40 build (before WIN-1: 8), 46 stop at `<poll.h>`; of the 40, 37 equal Linux (the 3: zone name, two with arguments that are not UTF-8) |
| Float printing and parsing against node | 504,196 printed, 200,012 parsed, 0 differences |
| Kit (`ficus-tests/win/kit.py --wine`) | 52 of 52 |

Linux is unchanged: the C of 118 programs from 47a468e6 and from this branch is token-identical after preprocessing with gcc
and clang (all additions are under `_WIN32`). The generated C *text* does change, so identity gates that compare text with a
build from before WIN-1 will report differences until their reference is rebuilt or listed.

## Differences: fixed

| Difference | Where | Fix |
|---|---|---|
| Text mode writes `\n` as `\r\n` (every program's output differed) | all stdio | binary mode, `runtime/fic_win.h:40` |
| Default 1 MB stack: a deep recursion exits 1 silently | `fic_rt.h:649` | `main` on a thread with 1 GB reserved, `fic_win.h:54` |
| `clock_gettime` needs winpthreads (link error) | `fic_sched.h` clocks | QueryPerformanceCounter, `fic_win.h:67` |
| No sleep: timers would busy-wait | `fic_sched.h:668` | `Sleep`, `fic_win.h:81` |
| No `SIGPIPE` (compile error in every `Cli` program) | `fic_io.h:18,26` | left out on Windows (see below) |
| Arguments in the ANSI code page | `fic_io.h:74` | wide argv to UTF-8, `fic_win.h:104` |
| Environment in the ANSI code page | `fic_io.h` getEnv, environment | wide environment to UTF-8, `fic_win.h:104` |
| `isatty` true for `NUL` | `Console.isTerminal` | `GetConsoleMode`, `fic_win.h:116` |
| `Time.here` offset always 0 | `fic_sched.h:606` | `localtime_s`, `gmtime_s`, `fic_win.h:122` |
| No `getline` (compile error with ports) | `fic_ports.h` runner | `fic_win.h:129` |
| Console shows UTF-8 as the OEM code page | console only | code page 65001, restored at exit, `fic_win.h:40` (not testable under Wine's redirect: check by eye) |
| `environ` redeclared (a warning in every `Cli` build) | `fic_io.h:69` | guarded |

## Differences: not fixed

| Difference | Where | Effect, and what it needs |
|---|---|---|
| No `poll`, no self-pipe | `fic_loop.h:31,49,188` | stdin reads, async externs, input ports do not compile (RW1, RW2) |
| stdin readiness | `fic_stdin.h:77,134` | console and pipe handles need a reader thread |
| `FileSystem` | `fic_fs.h:48,208,280,292,296` | `EDQUOT`, `st_mtim`, one-argument `mkdir` do not compile. Also needed before it is right: `O_BINARY` at `fic_fs.h:82,113`, wide UTF-8 paths (`open`, `stat`, `opendir` `:227`), `lstat` |
| Time zone name | `fic_sched.h:623`, `WebMisc.hs:152` | always "UTC"; Windows zone names are not IANA (ICU's `ucal_getDefaultTimeZone`) |
| Closed output pipe | `fic_io.h:26` | exit 0 instead of 141; the program keeps running |
| `abort()` (internal errors, out of memory) | runtime | exit code 3 instead of 134 |
| Arguments that are not valid UTF-8 | OS | a Windows command line cannot carry the bytes; U+FFFD count can differ |
| `--output=NAME.exe` rejected | `Make.hs:871` | RW7 |
| Native `.gui` | `NativeHarden.hs:44`, `HostReactor.hs` | RW6, and gui-host's `libficgui.a` for mingw |

## Checked, no change needed

- `long` is 32-bit: `-Wshorten-64-to-32 -Wformat` give no Windows-only warning on 56 compiled programs. Uses of `long`
  (`fic_sched.h:671` nanoseconds, `fic_ports.h:434,498` descriptor indices) are small values. One to widen when stdin is
  ported: `fic_stdin.h:86` returns a byte offset as `long` (wrong above 2 GiB of input).
- printf formats: the UCRT takes `%lld` and `%zu`.
- Float printing (`fic_format.h:20,27`, UCRT `snprintf` and `strtod`): exact, see above.
- `-ffp-contract=off`: clang honours it (with `-march=x86-64-v3` nbody has 13 fused operations without it, 0 with it);
  baseline x86-64 has none either way. `Native.ccFlags` passes it.

## RW1 to RW8 (GUI-W-DESIGN.md section 11)

| Id | After WIN-1 | Left to do | Lines | Slice |
|---|---|---|---|---|
| RW1 watch Windows handles | open | `fic_host.h:85`, `fic_host_rx.c:264-283,550`, `fic_loop.h:120`, `fic_ffi.h:101`: handle and kind | ~80 | B |
| RW2 `fic_post` without a pipe | open | event and `WaitForMultipleObjects` in `fic_loop.h` | ~120 | B |
| RW3 QPC clock | done | check it in the reactor once it builds | ~0 | B |
| RW4 FFI threads, async externs | open | winpthreads is in llvm-mingw (`fic_ffi_async.h:27`): link it statically; needs B's loop | ~20 | B |
| RW5 LLP64, printf, Float, fp-contract | done | `fic_stdin.h:86` with the stdin port | ~5 | B |
| RW6 Windows link recipe | part: UTF-8 argv and environment | `-static`, `-mwindows` for `.gui`, hardening flags, an `activeCodePage` UTF-8 manifest (paths) | ~70 | A |
| RW7 `.exe` output name | open | `Make.hs:871`, the report's file name, `.gui` to `.exe` | ~25 | A |
| RW8 cross-build from Linux | part: `--cc=` works | `--target=win64`, `FICUS_CC` lookup, UCRT check, a gate step running `kit.py --wine` | ~60 | A |

| Slice | Content | Lines | Sessions | Needed by |
|---|---|---|---|---|
| A: recipe | RW6, RW7, RW8 | ~155 | 1 | GUI K3 builds, testers |
| B: event loop | RW1, RW2, RW4, stdin reader thread (~80), RW3 and RW5 leftovers | ~305 | 2 | GUI W4 (B5); the 46 programs |
| C: files and OS | `FileSystem` (~120), zone name (~30), closed pipe (~15) | ~165 | 1 | CLI programs; not the GUI |

About 625 lines and 4 sessions. A then B for the GUI planner's W4; W2 and W3 need none of this.

## The Windows kit

    python3 -B ficus-tests/win/kit.py --elm bin/elmficWIN1 --mingw <x86_64-w64-mingw32-clang> --elm-home <copy of elm-home-difftest> \
      --out <dir> [--wine <WINEPREFIX>]

On Windows: unzip, run `run.bat`, send back `results.txt`.
