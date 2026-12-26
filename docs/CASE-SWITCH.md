# CASE-sw: `switch (tag)` for `case` on custom types

Status: measured and implemented (branch feat/case-sw, binary elmficCS2; CS1 had no GCC pragma). Module `Firmiana.Mono.CaseSwitch`, called from
`CGen.genCase`; `FIRMIANA_NO_CASESW=1` restores the chain.

## Before

`genCase` emitted one nested `if (cond) { .. } else { .. }` per branch; each condition re-reads the tag through the
header (`((fmn_hdr *)(s))->tag == Ku`), followed by the sub-pattern tests.

## Benchmark (part A)

`firmiana-tests/casesw/gen.py N REPS DIR [ext [runs]]`: a `Msg` with N constructors (shapes by `k % 4`: no argument, Int,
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

The compiler's own switch output (part B, before B2) reproduces these numbers within noise: GCC 0.75 / 0.83 / 2.20 at random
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

## B2: the rule for GCC (elmficCS2)

GCC is the default native compiler, and its jump table lost to its chain on a random tag. Second measurement, GCC 16
and Clang 23, N = 4 to 200 (the 10^8-call benchmark; seconds, minimum of 7; chain / switch / switch with
`-fno-jump-tables` = binary tree):

| N | gcc random | gcc runs | clang random: chain, tree | clang runs: chain, tree |
|---|---|---|---|---|
| 4 | .111 / .104 / .107 | .106 / .105 / .108 | .108, .104 | .106, .109 |
| 8 | .129 / .163 / .107 | .143 / .131 / .129 | .112, .111 | .158, .119 |
| 16 | .150 / .156 / .137 | .192 / .144 / .145 | .117, .115 | .166, .119 |
| 60 | .379 / .455 / .339 | .480 / .308 / .182 | .387, .290 | .187, .165 |
| 80 | .638 / .686 / .347 | .829 / .441 / .201 | .382, .268 | .160, .171 |
| 100 | .596 / .526 / .342 | .805 / .146 / .223 | .416, .309 | .156, .176 |
| 128 | .829 / .177 / .308 | .763 / .236 / .277 | .133, .213 | .160, .181 |
| 160 | .936 / .353 / .436 | 1.115 / .226 / .334 | .296, .311 | .159, .206 |
| 200 | 1.110 / .488 / .439 | 1.464 / .153 / .342 | .372, .328 | .205, .195 |

- GCC: the jump-table switch is slower than the chain on random input up to N = 80 (crossover about 90 to 100), so a
  threshold alone would leave GCC with the chain, up to 3 times slower than a tree, for N below 100 on runs. The tree is
  never slower than the chain, at any N, in either order. Where the table wins on runs (N = 100 and above, by 1.3 to 2.2
  times over the tree) the tree is still 3 to 4 times faster than the chain.
- Clang: the tree is slower than the chain (which Clang turns into a table) at N = 128 on random input (.133 to .213) and
  from N = 80 on runs (up to 30%). A flag in the native C flags would hit Clang, so it is not used.

Rule: switch everywhere (3 or more constructor branches), and a program that has a switch gets
`#if defined(__GNUC__) && !defined(__clang__)` / `#pragma GCC optimize ("no-jump-tables")` / `#endif` in its C, before the
generated functions (`CaseSwitch.gccPragma`). It is in the C text, so it holds for every harness, for `--output=x.c`
built by hand, and for `cc` of any family: Clang takes the chain-equal switch (a table), tcc ignores it. Programs
without a switch have no pragma and their text is unchanged. The pragma build equals `-fno-jump-tables` (same times at
N = 8..200). Suite check with GCC: only sievestream and wordfreq contain a switch; chain / switch / switch+pragma =
0.045 / 0.042 / 0.043 and 0.110 / 0.112 / 0.112 s (no change); the other 11 programs have the same C text.

Pragma check (`casesw/pragma_check.sh`, system GCC 16.2): after the pragma `-ffp-contract=off` still holds (no `vfmadd` for
`a*b+c` with `-mfma`; the control with `-ffp-contract=fast` has one), -O2 still applies (the code of `fmn_main` after the
pragma equals the build without the pragma and with `-fno-jump-tables`), and the `-Wall -Wextra` warnings still appear.
If a GCC version ever fails this, the fallback is `Native.hs` detecting GCC and adding `-fno-jump-tables`.

WASM has no threshold: with `-fno-jump-tables` (W4b) the switch compiles to the same code as the chain up to N = 60
and is faster at 200, so the same C serves native and WASM.

## Shape (part B)

The switch is used when 3 or more branches before the first catch-all test the top-level constructor of a scrutinee of
class CRef (tag in the header) or CEnum (the value is the tag); top-level aliases count. Each constructor gets a
`case` in the order of its first branch. Its branches keep source order as an if chain of their sub-pattern tests
only. A chain that can fail jumps to the catch-all with `goto d_<s>`; the label is written only when it is used, so
`-Wall` stays quiet. When there is no catch-all, a failing chain ends in `FMN_UNREACHABLE()`. Elm's first-match
order is kept because a branch of another constructor cannot match tag K, and nothing after a catch-all is reachable.

Bool never qualifies (2 constructors, no arguments). Literals, String, lists, tuples and records stay chains.

## Tests

- `firmiana-tests/casesw/run.py` (the gate step `casesw`): the benchmarks at N = 4, 8, 16, 60 and 200, random and runs,
  plus `Edge.elm` (goto fall-through, non-adjacent constructor branches, aliases, a variable catch-all, enum cases,
  case as a value, case in a tail loop). Each program is checked against Elm's output in these builds: switch C with
  gcc and clang at `-Wall -Wextra -pedantic` (no diagnostics), gcc with ASan and UBSan, the chain C, wasm32 with
  and without jump tables, and the pragma present exactly in the switch C. Expected result: 66 ok.
- Identity: with `FIRMIANA_NO_CASESW=1` the C text equals the merge base build for all 100 a3b-identity compiles and all
  66 t1a identity compiles. With the switch on, 13 suite and effects programs and 9 effects3 / e2review programs differ.
  They are listed in `identity-expect.txt`.
