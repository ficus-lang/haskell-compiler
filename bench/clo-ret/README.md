# CLO-RET trial (docs/notes/CLO-RET.md)

Hand edits of the C that `bin/elmficINTEG27b` (c7768bc0) generates; they rely on its generated names and text.

- `edit_cm.py typed|fallback IN.c OUT.c`: `bench/notes/repro/closure-maybe` (workspace root).
- `edit_calc.py IN.c OUT.c [--no-typed] [--inline]`: calc-adapted built with `ParseLoopCase.fmn` in place of
  `bench/morphic/common/src/ParseLoop.fmn` (`map`, `andThen`, `skipPre`, `skipPost` written with `case`).
- `measure.sh OUTDIR LABEL EXE [ARGS]`: lowest of 3 pinned runs, `cycles:u`, `instructions:u`, text size, md5 of stdout.

C from `make src/Main.fmn --optimize --output=X.c`; built with `-std=c99 -ffp-contract=off -O2 -mpopcnt` (TinyC:
`-std=c99`; WASM: the flags of terminal/src/Wasm.hs). Input of calc: `200`, then `calc_exprs.txt`, then a newline.
Checks: stdout against `bench/morphic/calc-adapted/expected.txt`; `-DFMN_STATS` (live 0); `-DFMN_UNBOX_CHECK`;
`-fsanitize=address,undefined -DFMN_NO_POOL`.

## CR-1 (23 December 2026, perf/cr1)

The pass is `Firmiana.Mono.CGen.ClosureRet`; `FIRMIANA_NO_CLORET=1` gives the program text of ficus 20e8e885 byte for byte; `fmn_code` in `runtime/fmn_rt.h` has the new fields in every program.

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

- `e1.py --compiler FIRMIANA --work DIR` (under `gatelock.sh run -x`): the self-hosted compiler from one translation of
  this tree, switch off and on; each `firmiana-e1` (gcc -O1) compiles the whole tree, 3 rounds in turn, medians.

| E1 | off | on | |
|---|--:|--:|--:|
| own C (bytes) | 82 496 097 | 83 213 917 | +0.9% |
| executable (bytes) | 28 320 056 | 29 301 448 | +3.5% |
| tested calls | 0 | 545 | |
| `firmiana-e1` peak memory (MB) | 1794 | 1790 | 0 |
| `firmiana-e1` instructions (G) | 728.2 | 693.4 | -4.8% |
| `firmiana-e1` cycles (G) | 614.9 | 597.0 | -2.9% |
| Haskell compiler making the C: peak (MB), one run | 8908 | 7946 | noise |

## CR-2 and CR-3 (24 December 2026, perf/cr23)

CR-2 is `Firmiana.Mono.UnboxClosure` (`FIRMIANA_NO_CLOSLOTS=1`: the C of 775dfa876), CR-3 `Firmiana.Mono.UnboxVersionC`
(`FIRMIANA_NO_UNBOXC=1`: the C of CR-2). `measure5.py` with `elmficINTEG31` (775dfa876) and `elmficCR23`, gcc 16.2.1
`-O2 -mpopcnt`, 5 interleaved rounds pinned to one CPU, medians, nothing else running (load 0.8 to 1.0).

| program | cycles (G) | | instructions (G) | | seconds | | tested calls |
|---|--:|--:|--:|--:|--:|--:|--:|
| calc | 13.322 | 13.241 | 39.523 | 39.523 | 2.717 | 2.699 | 0 |
| parse_json | 9.393 | 9.409 | 29.334 | 29.334 | 1.931 | 1.936 | 1 |
| state | 0.738 | 0.738 | 2.894 | 2.894 | 0.170 | 0.170 | 3 |
| record | 0.256 | 0.256 | 0.912 | 0.912 | 0.072 | 0.072 | 5 |
| closure-maybe | 0.501 | 0.161 | 2.401 | 0.601 | 0.122 | 0.053 | 1 |
| calc-case | 7.337 | 6.541 | 20.853 | 14.927 | 1.510 | 1.340 | 3 |
| parse_json-case | 4.932 | 4.564 | 15.238 | 11.466 | 1.036 | 0.957 | 6 |

- calc and parse_json do not gain: their parser results are given to `Maybe.andThen` and `Maybe.map`, which need the
  cell. With slots there anyway calc was 19% slower (3.216 against 2.709 G on a smaller input), so a type gets slots
  only when at least two calls take them for each call that needs the cell.
- `-case`: both sides with `case` in place of those two functions in the parser library (`case_lib.py`), as in the
  note's trial; that edit alone takes calc from 13.3 to 7.3 G. CR-4 would do it in the compiler.
- GCC copied returned slots of 24 bytes with a 16 byte load over two 8 byte stores (a store forwarding stall, up to 35%
  of calc's cycles); such slots are now returned field by field and `unflat` is not inlined.

`e1.py --off FIRMIANA_NO_CLOSLOTS`, the same sources, 3 rounds in turn, medians:

| E1 | off | on | |
|---|--:|--:|--:|
| own C (bytes) | 90 116 892 | 91 913 206 | +2.0% |
| executable (bytes) | 31 618 680 | 31 732 512 | +0.4% |
| tested calls | 584 | 847 | |
| `firmiana-e1` peak memory (MB) | 2018 | 2018 | 0 |
| `firmiana-e1` instructions (G) | 870.2 | 859.7 | -1.2% |
| `firmiana-e1` cycles (G) | 517.0 | 514.3 | -0.5% (within the spread of the rounds) |

## CR-4 (24 December 2026, perf/cr4)

CR-4 is `Firmiana.Mono.InlineMatch` (`FIRMIANA_NO_INLINEMATCH=1`: the C of 556e30199). A call `f .. (g ..) ..` is replaced by
the body of `f` when `f` does not call itself, its body is a `case` on a parameter used nowhere else, and the argument
is a call whose result can come as slots. Size limit: 24 nodes for `f`, and 24 for a function put in a branch (200 if
that is its only use). The call stays when an argument after the matched one needs evaluation (Elm's order).
`measure5.py` with `elmficINTEG31` (775dfa876) and `elmficCR4`, as above (load 0.8 to 1.1).

| program | cycles (G) | | instructions (G) | | seconds | | tested calls |
|---|--:|--:|--:|--:|--:|--:|--:|
| calc | 13.220 | 6.466 | 39.523 | 14.927 | 2.711 | 1.335 | 3 |
| parse_json | 9.318 | 4.684 | 29.334 | 11.466 | 1.916 | 0.980 | 6 |
| closure-maybe | 0.502 | 0.162 | 2.401 | 0.601 | 0.123 | 0.052 | 1 |
| state | 0.729 | 0.738 | 2.894 | 2.894 | 0.169 | 0.169 | 3 |
| record | 0.255 | 0.255 | 0.912 | 0.912 | 0.072 | 0.071 | 5 |
| lisp | 16.594 | 15.315 | 53.435 | 51.082 | 3.399 | 3.140 | 0 |
| unify | 1.062 | 0.775 | 2.936 | 1.764 | 0.249 | 0.190 | 6 |

- calc and parse_json now run the instructions of the `-case` programs above (14.927 and 11.466 G) from the unchanged
  library.
- CR-3's rule (slots only when at least two calls take them for each call that needs the cell) stays. In calc the types
  with slots are now 17:0, 6:0 and 19:0; two types are refused at 0:1. Ratios 1 and 2 give the same C; no rule gives
  597 bytes more.
- Limits of 12, 24 and 60 nodes give the same C for calc and parse_json.

`e1.py --off FIRMIANA_NO_INLINEMATCH`, the same sources, 3 rounds in turn, medians:

| E1 | off | on | |
|---|--:|--:|--:|
| own C (bytes) | 92 741 643 | 93 118 296 | +0.4% |
| executable (bytes) | 32 000 048 | 31 815 944 | -0.6% |
| tested calls | 849 | 879 | |
| `firmiana-e1` peak memory (MB) | 2036 | 2035 | 0 |
| `firmiana-e1` instructions (G) | 868.7 | 868.2 | -0.1% |
| `firmiana-e1` cycles (G) | 525.7 | 526.3 | +0.1% (within the spread of the rounds) |

Against the own C of perf/cr23 (91 913 206 bytes) the total is +1.3%: 0.9% is the C of the pass's own source, which is
in both columns here.
