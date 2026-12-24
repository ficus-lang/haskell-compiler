# CLO-RET trial (docs/notes/CLO-RET.md)

Hand edits of the C that `bin/elmficINTEG27b` (c7768bc0) generates; they rely on its generated names and text.

- `edit_cm.py typed|fallback IN.c OUT.c`: `bench/notes/repro/closure-maybe` (workspace root).
- `edit_calc.py IN.c OUT.c [--no-typed] [--inline]`: calc-adapted built with `ParseLoopCase.fic` in place of
  `bench/morphic/common/src/ParseLoop.fic` (`map`, `andThen`, `skipPre`, `skipPost` written with `case`).
- `measure.sh OUTDIR LABEL EXE [ARGS]`: lowest of 3 pinned runs, `cycles:u`, `instructions:u`, text size, md5 of stdout.

C from `make src/Main.fic --optimize --output=X.c`; built with `-std=c99 -ffp-contract=off -O2 -mpopcnt` (TinyC:
`-std=c99`; WASM: the flags of terminal/src/Wasm.hs). Input of calc: `200`, then `calc_exprs.txt`, then a newline.
Checks: stdout against `bench/morphic/calc-adapted/expected.txt`; `-DFIC_STATS` (live 0); `-DFIC_UNBOX_CHECK`;
`-fsanitize=address,undefined -DFIC_NO_POOL`.

## CR-1 (23 December 2026, perf/cr1)

The pass is `Ficus.Mono.CGen.ClosureRet`; `FICUS_NO_CLORET=1` gives the program text of ficus 20e8e885 byte for byte; `fic_code` in `runtime/fic_rt.h` has the new fields in every program.

- `check.sh DIR`: `state`, `record` and closure-maybe: switch off = base C, gcc and clang without warnings, ASan+UBSan
  with 0 live objects, `--no-rc`.
- `measure5.py --dir DIR`: base (`elmficH20e8e885`) against `elmficCR1`, gcc 16.2.1 `-O2 -mpopcnt`, 5 interleaved
  rounds pinned to one CPU, medians. Load 2.3 to 3.4 (a post job was running).

| program | cycles (G) | | instructions (G) | | seconds | | tested calls |
|---|--:|--:|--:|--:|--:|--:|--:|
| state | 1.462 | 0.736 | 4.924 | 2.834 | 0.331 | 0.179 | 3 |
| record | 0.781 | 0.258 | 2.049 | 0.915 | 0.186 | 0.075 | 5 |
| closure-maybe | 0.495 | 0.493 | 2.381 | 2.381 | 0.127 | 0.127 | 0 (same C) |
| calc | 13.616 | 13.733 | 38.982 | 38.982 | 2.894 | 2.908 | 0 (same C) |
| parse_json | 9.526 | 9.510 | 28.845 | 28.799 | 2.044 | 2.028 | 1 |
| calc-adapted | 4.070 | 4.153 | 9.888 | 9.888 | 0.882 | 0.888 | 0 (same C) |
| parse_json-adapted | 3.046 | 3.018 | 8.216 | 8.189 | 0.673 | 0.665 | 1 |

- `e1.py --compiler FICUS --work DIR` (under `gatelock.sh run -x`): the self-hosted compiler from one translation of
  this tree, switch off and on; each `ficus-e1` (gcc -O1) compiles the whole tree, 3 rounds in turn, medians.

| E1 | off | on | |
|---|--:|--:|--:|
| own C (bytes) | 82 496 097 | 83 213 917 | +0.9% |
| executable (bytes) | 28 320 056 | 29 301 448 | +3.5% |
| tested calls | 0 | 545 | |
| `ficus-e1` peak memory (MB) | 1794 | 1790 | 0 |
| `ficus-e1` instructions (G) | 728.2 | 693.4 | -4.8% |
| `ficus-e1` cycles (G) | 614.9 | 597.0 | -2.9% |
| Haskell compiler making the C: peak (MB), one run | 8908 | 7946 | noise |
