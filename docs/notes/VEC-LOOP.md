# VEC-LOOP: the bounds tests of the culling loops

Branch perf/vec-loop: integ/dec28 d1fd48e1 + perf/h22-8 9e22bab6 (0f22a60b, "merged").

## 1. What each access costs today

`countsplit` (bench/gourdon), instructions:u: sieve 1e10 33.8 G, 79% in `cull8` (Sieve.Cull8.turns inlined); Gourdon 1e15 22.9 G:
`cullD` (the counted cull, countedLo/Hi inlined) 34%, `countAt` 26%, `aLoop` 13%, `muChunks` (`compact`, `querySelected`) 12%.

Per byte cull in `turns`, gcc -O2 makes about 11 instructions where 1 (`orb $m, 0x28(%rax,%r8)`) would do:

- `byteAt c bytes` (Vector.get with a default): `0 <= c` and `c < len`, two branches;
- `Vector.set c (or ...) bytes`: `(uint64_t) c < len` again;
- the length is loaded again after each byte store (a `uint8_t` store may alias the header);

The counted cull adds the same for the block count (`c >> 6`); `compact` one test per store. The rc test is hoisted already.

## 2. Why the guards leave them

- StrideGuard (PT-1): `if c < to then <turn> else <exit>` (`stride`, `countedStride`) reads as a loop going down: refused "exit".
  `turns`, `countedLo/Hi` exit on `hi < to` but index by other cursors: an index must be a form of the counter.
- `compact` stores at `found`, which grows by 0 or 1 a turn: no rule.
- `countAt`: no loop, an index from a value (number theory); left.

## 3. Hand edits (bench/vec-loop/hand.py) and the built rules

Hand edit: before each loop a guarded fast loop (one test at entry, then `d[c] |= m`), else the generated loop.

Built (79d8869a, Firmiana.Mono.VecLoop; PT-1's StrideGuardCheck proves them from the body; FIRMIANA_NO_VECLOOP=1 gives PT-1's C byte for byte):

- **R1 flipped exit:** `if x < e then T else X`, all self tail calls in T, is the up loop `x >= e -> X`.
- **R2 followers:** an Int parameter f passed on as `f + s` (the counter's step) may stand for the counter in an index. Entry
  `0 <= f <= x`: then `f <= x < e` every turn, PT-1's bound `((a*(e-1)+c) >> k) < len` covers it, `f + s` cannot wrap.
- **R3 counters by 0 or 1:** g passed on as `g + d`, every result of d the literal 0 or 1 (through if, case, let, calls): at most
  `e - x` turns, so entry `0 <= g <= 2^56` and `g + (e - x) <= len` bound the index g.
- F reads no length: no rule to keep it in a local. F of R1, R2 loops: up to 480 nodes (PT-1: 120).

`countsplit`: 25 loops claimed (17 before). Tests: strideguard cases V1-V3 (239 faults rejected), R1Refused's `goesOn` now claimed.

## 4. Measurements

Interleaved with Haskell LLVM (bench/h22-8/mm.py), 5 rounds, median G cycles (s at 5 G/s); nq/running empty, load 0.8 to 1.2. "Hand" for Gourdon includes `compact`.

| case | merged | hand | built | Haskell LLVM | merged / LLVM | built / LLVM |
|---|---|---|---|---|---|---|
| sieve 1e10 | 8.60 (1.72) | 5.97 (1.19) | 5.79 (1.16) | 5.46 (1.09) | 1.58 | **1.06** |
| G instructions | 33.8 | 11.0 | 13.0 | 5.8 | | |
| Gourdon 1e15 | 5.50 (1.10) | 4.74 (0.95) | | 3.66 (0.73) | 1.50 | |
| Gourdon 1e16 | 22.68 (4.54) | | 20.64 (4.13) | 14.87 (2.97) | 1.53 | 1.39 |

Counts right at sieve 1e9, 1e10, 1e11 and Gourdon 1e15, 1e16, 1e17. The sieve passes the 1.10 gate; Gourdon does not: its rest is
`countAt` (37% of cycles: a division by 30, a table and two dependent loads per query), the counted cull's two read-modify-writes, `muChunks`.
