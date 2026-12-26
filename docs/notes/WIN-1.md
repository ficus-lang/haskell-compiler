# WIN-1: Firmiana programs on Windows x86-64, cross-built on Linux (2026-12-10)

Branch `feat/win1` from ficus 47a468e6. Compiler `bin/elmficWIN1`. Toolchain: llvm-mingw 20261202 (LLVM 23.1.7, UCRT) in
`FiccusDevel/tools/llvm-mingw-20261202/`, from
https://github.com/mstorsjo/llvm-mingw/releases/download/20261202/llvm-mingw-20261202-ucrt-ubuntu-22.04-x86_64.tar.xz
(sha256 `a6e2251b0e80035795726afe6b8f5be7c095826ff28434188ce18c4b82f0802b`). Windows runs so far are under Wine 11.23 only.

## Answer

Yes for console programs, with stdin, input ports, C shims and `Concurrent.spawn` since WIN-B (WIN-B.md), and with
`FileSystem` since WIN-C (WIN-C.md).

    fmn make src/Main.fmn --output=app --target=win64        # writes app.exe (WIN-A.md)

The exe imports only the Universal CRT and KERNEL32, and WS2_32 when it has the event loop.

## Results (Wine)

| Test | Result |
|---|---|
| 16 suite programs, `--rc` and `--no-rc` | 32 build; 30 run, byte-equal to the goldens and to Linux (nbody, fannkuch `--no-rc` need over 4 GiB) |
| `runtime/test.sh`'s 18 C tests | 18 build and run, byte-equal |
| IO and effects test programs (86) | 40 build (before WIN-1: 8), 46 stop at `<poll.h>`; of the 40, 37 equal Linux (the 3: zone name, two with arguments that are not UTF-8) |
| Float printing and parsing against node | 504,196 printed, 200,012 parsed, 0 differences |
| Kit (`firmiana-tests/win/kit.py --wine`) | 52 of 52 |

Linux is unchanged: the C of 118 programs from 47a468e6 and from this branch is token-identical after preprocessing with gcc
and clang (all additions are under `_WIN32`). The generated C *text* does change, so identity gates that compare text with a
build from before WIN-1 will report differences until their reference is rebuilt or listed.

## Differences: fixed

| Difference | Where | Fix |
|---|---|---|
| Text mode writes `\n` as `\r\n` (every program's output differed) | all stdio | binary mode, `runtime/fmn_win.h:40` |
| Default 1 MB stack: a deep recursion exits 1 silently | `fmn_rt.h:649` | `main` on a thread with 1 GB reserved, `fmn_win.h:54` |
| `clock_gettime` needs winpthreads (link error) | `fmn_sched.h` clocks | QueryPerformanceCounter, `fmn_win.h:67` |
| No sleep: timers would busy-wait | `fmn_sched.h:668` | `Sleep`, `fmn_win.h:81` |
| No `SIGPIPE` (compile error in every `Cli` program) | `fmn_io.h:18,26` | left out on Windows (see below) |
| Arguments in the ANSI code page | `fmn_io.h:74` | wide argv to UTF-8, `fmn_win.h:104` |
| Environment in the ANSI code page | `fmn_io.h` getEnv, environment | wide environment to UTF-8, `fmn_win.h:104` |
| `isatty` true for `NUL` | `Console.isTerminal` | `GetConsoleMode`, `fmn_win.h:116` |
| `Time.here` offset always 0 | `fmn_sched.h:606` | `localtime_s`, `gmtime_s`, `fmn_win.h:122` |
| No `getline` (compile error with ports) | `fmn_ports.h` runner | `fmn_win.h:129` |
| No `poll`, no self-pipe | `fmn_loop.h` | WIN-B: an event and `WaitForMultipleObjects`, `fmn_win_loop.h`, `fmn_win_wait.h` |
| stdin cannot be waited for | `fmn_stdin.h`, `fmn_runner_input.h` | WIN-B: a reader thread, `fmn_win_loop.h` |
| `Concurrent.spawn`: thread stacks, timed waits, `ftrylockfile`, the count of the cores | `fmn_mt_*.h` | WIN-B: `fmn_mt_win.h`, `fmn_mt_clock.h` |
| Console shows UTF-8 as the OEM code page | console only | code page 65001, restored at exit, `fmn_win.h:40` (not testable under Wine's redirect: check by eye) |
| `environ` redeclared (a warning in every `Cli` build) | `fmn_io.h:69` | guarded |

## Differences: not fixed

| Difference | Where | Effect, and what it needs |
|---|---|---|
| `FileSystem` | fixed by WIN-C | `fmn_win_fs.h`; what Windows cannot do: WIN-C.md |
| Time zone name | fixed by WIN-C | `fmn_win_zone.h`; still "UTC" without `icu.dll` (before Windows 10 1903) |
| Closed output pipe | fixed by WIN-C | exit 141, `fmn_win_out.h`; not for the stdio calls of C shims |
| `abort()` (internal errors, out of memory) | runtime | exit code 3 instead of 134 |
| Arguments that are not valid UTF-8 | OS | a Windows command line cannot carry the bytes; U+FFFD count can differ |
| `--output=NAME.exe` | fixed by WIN-A with `--target=win64` | RW7 |
| Native `.gui` | recipe done by WIN-A | gui-host's `libfmngui.a` for mingw (WIN-A.md) |

## Checked, no change needed

- `long` is 32-bit: `-Wshorten-64-to-32 -Wformat` give no Windows-only warning on 56 compiled programs. Uses of `long`
  (`fmn_sched.h:671` nanoseconds, `fmn_ports.h:434,498` descriptor indices) are small values. `fmn_stdin.h`'s byte offsets
  were `long`; WIN-B made them `int64_t`.
- printf formats: the UCRT takes `%lld` and `%zu`.
- Float printing (`fmn_format.h:20,27`, UCRT `snprintf` and `strtod`): exact, see above.
- `-ffp-contract=off`: clang honours it (with `-march=x86-64-v3` nbody has 13 fused operations without it, 0 with it);
  baseline x86-64 has none either way. `Native.ccFlags` passes it.

## RW1 to RW8 (GUI-W-DESIGN.md section 11)

| Id | After WIN-1 | Left to do | Lines | Slice |
|---|---|---|---|---|
| RW1 watch Windows handles | done (WIN-B): a handle and its kind | | | B |
| RW2 `fmn_post` without a pipe | done (WIN-B): a manual-reset event | | | B |
| RW3 QPC clock | done, checked in the loop and in the reactor (WIN-B) | | | B |
| RW4 FFI threads, async externs | done (WIN-B): winpthreads, static | | | B |
| RW5 LLP64, printf, Float, fp-contract | done, `fmn_stdin.h` too (WIN-B) | | | B |
| RW6 Windows link recipe | done (WIN-A) | | | A |
| RW7 `.exe` output name | done (WIN-A) | | | A |
| RW8 cross-build from Linux | done (WIN-A): `--target=win64`, `FIRMIANA_CC`, UCRT check, gate step `win` | | | A |

| Slice | Content | Lines | Sessions | Needed by |
|---|---|---|---|---|
| A: recipe (done, WIN-A) | RW6, RW7, RW8 | ~155 | 1 | GUI K3 builds, testers |
| B: event loop (done, WIN-B) | RW1, RW2, RW4, stdin reader thread, RW3 and RW5 leftovers, the MT runtime | ~480 | 1 | GUI W4 (B5); the 46 programs |
| C: files and OS (done, WIN-C) | `FileSystem`, zone name, closed pipe | ~600 | 1 | CLI programs; not the GUI |

The compiler itself on Windows is WIN-D (WIN-C.md).

## The Windows kit

    python3 -B firmiana-tests/win/kit.py --elm bin/elmficWIN1 --mingw <x86_64-w64-mingw32-clang> --elm-home <copy of elm-home-difftest> \
      --out <dir> [--wine <WINEPREFIX>]

On Windows: unzip, run `run.bat`, send back `results.txt`.
