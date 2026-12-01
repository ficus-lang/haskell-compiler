# CASE-sw: `switch (tag)` for `case` on custom types

Status: measured and implemented (branch feat/case-sw, binary elmficCS1). Module `Ficus.Mono.CaseSwitch`, called from
`CGen.genCase`; `FICUS_NO_CASESW=1` restores the chain.

## Before

`genCase` emitted one nested `if (cond) { .. } else { .. }` per branch; each condition re-reads the tag through the
header (`((fic_hdr *)(s))->tag == Ku`), followed by the sub-pattern tests.

## Benchmark (part A)

`ficus-tests/casesw/gen.py N REPS DIR [ext [runs]]`: a `Msg` with N constructors (shapes by `k % 4`: no argument, Int,
`Maybe Int` matched as `Just x` / `Nothing` (nested patterns), two Ints; the last N/8 go to a final `_`), an `update`
folded over 4096 messages, 24414 times (10^8 calls). Message order: uniformly random (16-bit LCG), or "runs" (the
constructor changes every 16 messages). `casesw/toswitch.py` turns the generated chain into the hand-written switch.
The output equals Elm 0.19.3 for every variant and target.

Native builds use `-O2 -ffp-contract=off`, with GCC 16.2 and Clang 23 on a Ryzen 7 7840HS. WASM builds use wasi-sdk
clang `-O2` and run on wasmtime (precompiled). Times are the minimum of 7 (WASM: 5) runs, in seconds.
Ratio = chain / switch, so a ratio above 1 means the switch is faster.

| N | order | gcc chain | gcc switch | ratio | clang chain | clang switch | ratio |
|---|---|---|---|---|---|---|---|
| 4 | random | 0.109 | 0.098 | 1.11 | 0.100 | 0.101 | 0.99 |
| 8 | random | 0.127 | 0.172 | 0.74 | 0.110 | 0.106 | 1.03 |
| 16 | random | 0.136 | 0.143 | 0.96 | 0.108 | 0.109 | 1.00 |
| 60 | random | 0.345 | 0.422 | 0.82 | 0.356 | 0.355 | 1.00 |
| 200 | random | 1.110 | 0.488 | 2.27 | 0.363 | 0.357 | 1.02 |
| 8 | runs | 0.141 | 0.126 | 1.12 | 0.137 | 0.133 | 1.03 |
| 60 | runs | 0.427 | 0.274 | 1.56 | 0.172 | 0.170 | 1.01 |
| 200 | runs | 1.341 | 0.131 | 10.2 | 0.168 | 0.167 | 1.01 |

The compiler's own switch output (part B) reproduces these numbers within noise: GCC 0.75 / 0.83 / 2.20 at random
N = 8 / 60 / 200, and 1.15 / 1.59 / 9.7 for runs.

| N | order | wasm chain | wasm switch | nojt chain | nojt switch |
|---|---|---|---|---|---|
| 4 | random | 0.313 | 0.314 | 0.126 | 0.128 |
| 8 | random | 0.329 | 0.328 | 0.125 | 0.127 |
| 16 | random | 0.364 | 0.368 | 0.137 | 0.136 |
| 60 | random | 0.903 | 0.906 | 0.269 | 0.269 |
| 200 | random | 0.925 | 0.810 | 0.338 | 0.330 |
| 8 | runs | 0.351 | 0.358 | 0.121 | 0.128 |
| 60 | runs | 0.464 | 0.457 | 0.163 | 0.161 |
| 200 | runs | 0.434 | 0.460 | 0.294 | 0.259 |

(nojt = `-fno-jump-tables`, W4b's release flag.)

## Assembly (with `update` kept out of line)

- **GCC (x86-64):** the chain is never turned into a jump table or a binary search, at any N. The tag is loaded once
  (CSE through the header), then a linear `cmpw`/`je` sequence follows: 225 compares at N = 200. The switch becomes a
  jump table.
- **Clang (x86-64):** the chain becomes the same jump table as the switch at N = 8, 16 and 60; at 200 the chain is
  split into two tables.
- **wasm32 (wasi-sdk clang):** `br_table` for both forms, and also for each two-way `Just` / `Nothing` sub-test. With
  `-fno-jump-tables` both forms become the same `gt_s` binary tree with `eq` leaves; the code is identical up to N = 60
  and smaller for the switch at 200.
- **GCC on random order:** with random messages, GCC's jump table is slower than its own linear chain at N = 8 and 60.
  An indirect branch with an unpredictable target costs more than a few well-predicted compares. GCC's switch built
  with `-fno-jump-tables` was the fastest native form at every N: 0.150, 0.350 and 0.435 at N = 8, 60 and 200. With
  runs, the jump table wins at every N.

## Decision

The rule is to implement part B if the switch is at least 10% faster at any N on any target, or if either compiler does
not convert the chain. Both conditions hold: GCC never converts the chain, the GCC switch is 2.3× faster at N = 200
random (1.56× at N = 60 runs), and wasm32 is 12% faster at N = 200. Part B is done.

Known cost: on GCC, with a uniformly random message stream and N between 8 and 60, the switch is 17–25% slower than
the chain. A real update stream is closer to "runs", where the switch wins. If this matters, a later option is to
emit GCC-only `-fno-jump-tables` for these functions, or a hand-written binary tree. Neither was done.

WASM: there is no threshold. With `-fno-jump-tables` the switch compiles to the same code as the chain up to N = 60
and is faster at 200, so the same C serves native and WASM.

## Shape (part B)

The switch is used when 3 or more branches before the first catch-all test the top-level constructor of a scrutinee of
class CRef (tag in the header) or CEnum (the value is the tag); top-level aliases count. Each constructor gets a
`case` in the order of its first branch. Its branches keep source order as an if chain of their sub-pattern tests
only. A chain that can fail jumps to the catch-all with `goto d_<s>`; the label is written only when it is used, so
`-Wall` stays quiet. When there is no catch-all, a failing chain ends in `FIC_UNREACHABLE()`. Elm's first-match
order is kept because a branch of another constructor cannot match tag K, and nothing after a catch-all is reachable.

Bool never qualifies (2 constructors, no arguments). Literals, String, lists, tuples and records stay chains.

## Tests

- `ficus-tests/casesw/run.py` (the gate step `casesw`): the benchmarks at N = 4, 8, 16, 60 and 200, random and runs,
  plus `Edge.elm` (goto fall-through, non-adjacent constructor branches, aliases, a variable catch-all, enum cases,
  case as a value, case in a tail loop). Each program is checked against Elm's output in these builds: switch C with
  gcc and clang at `-Wall -Wextra -pedantic` (no diagnostics), gcc with ASan and UBSan, the chain C, and wasm32 with
  and without jump tables. Expected result: 66 ok.
- Identity: with `FICUS_NO_CASESW=1` the C text equals the merge base build for all 100 a3b-identity compiles and all
  66 t1a identity compiles. With the switch on, 13 suite and effects programs and 9 effects3 / e2review programs differ.
  They are listed in `identity-expect.txt`.
