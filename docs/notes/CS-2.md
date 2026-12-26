# CS-2: the C of a large program in N files

26 Dec 2026, perf/cs2 on perf/cs5. `make --output=PROG` (not a development build) of a program with more than 4 MB of its own C writes
`elm-stuff/ficus-native/PROG.parts/program.h` and `partNN.c` (one for each 1.5 MB, 2 to 32) and compiles them side by side.
`--output=x.c` is one file, as before. Modules: `Ficus.Mono.CGen.Items` (cuts the finished C into top level items), `CGen.Split` (divides them),
`NativeSplit` (writes, compiles).

## What goes where

- Header: runtime and types. Writable runtime variables, thread locals and `fic_code` objects (closures are told apart by their address) are
  defined in part 0 and hidden `extern` elsewhere.
- Runtime functions stay `static` in every file and so inlinable; those with a body over 600 bytes have one copy.
- The program's functions are divided in order. A variable is in the first file that uses it; what one file alone uses stays `static`.
  String literals (never written) are copied.
- One file stays: a program function under `#if`, a text Items cannot read, TinyC, `.gui`, `--debug` on macOS (its debugger reads the objects).

## Compiling

- The compilers are started together and waited for in order. That needs no thread: the self-hosted compiler does the same on every system (posix_spawn, CreateProcess).
- Number at a time: processors, but at most (free memory - 1 GB) / 500 MB; measured up to 370 MB each. Linux reads /proc; macOS asks sysctl and
  counts half of the memory; Windows takes NUMBER_OF_PROCESSORS, at most 4. `FICUS_CC_JOBS=N` overrides it, `FICUS_SPLIT_LIMIT=BYTES` the limit.
- Messages go to a file and are shown when their compiler ends. The first failure stops the others and gives the report of today, with that
  part's command and exit code.

## Measured

The compiler's own source, 99 MB of C, 32 files, 8 at a time; Ryzen 7840HS (8 cores). "Speed": the resulting compiler compiles itself to C.

| | C compile, one file | 32 files | speed, one file | 32 files |
|---|---|---|---|---|
| clang 23 -O2 | 213 s | 29.4 to 30.6 s | 59.0, 59.7 s | 56.3 s |
| clang 23 -O1 | | 26.9 s | | 56.9, 56.6 s |
| clang 17 -O2 | 341 s | 48.3 s | | 55.7, 55.9 s |
| gcc -O2 | 467 s | 61.3 s (48 files) | 58.0, 57.8 s | 54.8, 54.7 s |
| gcc -O1 | 206 s | 36.7 s | 68.3, 69.1 s | 64.1 s |

Peak of the compilers together: 1.7 GB (clang), 2.9 GB (gcc); as one file gcc takes 8.9 GB. The self-hosted compiler writes the same files and
gets the same binary. Dividing takes 1.8 s (self-hosted 2.3 s). 64 files are no faster; 20 are slower (36 s).

Size limit: 6.7 MB of own C as one file takes 25 s (gcc) or 13 s (clang), in 2 files 15 or 7 s; 30 MB takes 111 or 53 s, in 10 files 28 or 13 s.
At 4 MB one file is about 15 or 8 s. The largest test program has 1.4 MB with the runtime.

## Default compiler

Recommendation: keep gcc for programs of one file; for a divided program take clang if it is installed (17 and 23 both beat gcc -O2), else gcc.
Not built: a decision for the user.

## Tests

`ficus-tests/csplit` (gate step `csplit`; part of `devself` for the self-hosted compiler): every program as one file and with the limit 0: same exit status,
output and counts, no writable symbol twice, and a C compiler that fails.
