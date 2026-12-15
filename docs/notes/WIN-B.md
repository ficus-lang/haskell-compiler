# WIN-B: the event loop on Windows (2026-12-15)

Branch `feat/win-b` from feat/win-a ff26b88c. `--target=win64` now builds programs that read stdin, have incoming ports, declare an
`extern` (pure, task, async) or call `Concurrent.spawn`, and native reactors with C shims. Only `FileSystem` still stops in the C
compiler (WIN-C). Checked under Wine 11.23 only: full kit 210 of 210, gate step `win` 47 cases, 0 failed.

## How it works

| Item | Where | What |
|---|---|---|
| RW1 | `fic_host.h`, `fic_ffi.h`, `fic_host_rx.c` | `watch`, `unwatch`, `fic_ffi_watch` take an `intptr_t` and a kind: `FIC_WATCH_SOCKET` or `FIC_WATCH_HANDLE` (stays signalled: manual-reset event, process, thread). Poll bits are winsock2.h's. Unwatches come before watches |
| RW2 | `fic_win_loop.h`, `fic_win_wait.h` | `fic_post` sets a manual-reset event; the drain resets it. The wait is `WaitForMultipleObjects`. All sockets share one event (`WSAEventSelect`, readiness by `WSAPoll`); handles past the 64th are waited for by the thread pool, so there is no limit |
| stdin | `fic_win_loop.h` | A file, `NUL` and a pipe with data are read directly. Otherwise a thread does one blocking read, only when the program waits for input. A console is read as UTF-16, with Ctrl+Z at the start of a line as the end of input |
| RW5 | `fic_stdin.h` | offsets are `int64_t` |
| RW4 | `Win64.hs` | `-lwinpthread -lws2_32` after the objects, static. No new DLL but ws2_32 |
| MT | `fic_mt_win.h`, `fic_mt_clock.h` | see below |
| RW3 | no change | the clock and timers hold in the loop and in the reactor: never early |

## Worth knowing

- **Shims:** a watched socket becomes non-blocking and stays so (`fic_ffi.h` says it). `fic_ffi_watch` has another parameter list on
  Windows, so a shim that watches needs an `#ifdef _WIN32`.
- winpthreads' `pthread_create` commits the whole stack it is given. The workers (1 GB each) are therefore started with
  `_beginthreadex` and a reservation.
- winpthreads refuses `CLOCK_MONOTONIC` for condition variables: relative waits, as on macOS.
- At a crash or exit beside workers a helper thread flushes stdout, at most 100 ms.
- Windows gives `FD_WRITE` only after a failed send, so a POLLOUT watch that is not ready is polled every 20 ms. A GUI host needs this too.

## Linux

The C text changes in programs with the loop or the workers (Windows sections), as with WIN-1. The machine code does not: gcc and clang
`-O2` objects of 17 programs, `--rc` and `--no-rc`, are identical to elmficWINA's (68 of 68). `identity-expect.txt` says so.

## Tests

`ficus-tests/win/loopcases.py` (in the kit and so in the gate step `win`): cases of the io, ffi, t1a, t1c2, t1c3, effects2 and effects3 steps,
against a Linux build; `win-watch` (200 handles, 100 sockets, reuse of a handle's number, refused connections,
a full socket, `fic_post` from 4 threads, timers); `win-reactor` (a native .gui on a small host, `rxhost.c`, with a restart). `--full` runs all.
`console.bat` in the kit is a hand check: a console cannot be scripted.

## Left

Real Windows: `FiccusDevel/results/winb-kit`. WIN-C: `FileSystem`, zone name, closed pipe.
