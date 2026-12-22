# VEC-LOOP: the bounds tests of the culling loops (step 1: findings and hand edits)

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

- RangeGuard: only loops over a range (`Iter`).
- StrideGuard (PT-1): `if c < to then <turn> else <exit>` (`stride`, `countedStride`) reads as a loop going down: refused "exit".
  `turns`, `countedLo/Hi` exit on `hi < to` but index by other cursors: an index must be a form of the counter.
- `compact` stores at `found`, which grows by 0 or 1 a turn: no rule.
- `countAt`: no loop, an index from a value (number theory); left.

## 3. Hand edits (bench/vec-loop/hand.py)

Before each loop a guarded fast loop (one test at entry, then `d[c] |= m`), else the generated loop. Terms: `0 < p <= 2^62`,
`to <= 2^56`, `to <= len`, each cursor `0 <= c_k <= hi`, blocks `((to-1) >> 6) < len`; `compact`: `found + (length - t) <= len`. Counts equal.

One thread, interleaved with the Haskell LLVM builds (bench/h22-8/mm.py), 5 rounds, median; nq/running empty, load 0.9 to 1.2.
Seconds at 5 G cycles a second.

| case | merged | hand (cull loops) | + compact | Haskell LLVM | merged / LLVM | best / LLVM |
|---|---|---|---|---|---|---|
| sieve 1e10, G cycles (s) | 8.69 (1.74) | 5.97 (1.19) | | 5.41 (1.08) | 1.61 | **1.10** |
| sieve 1e10, G instructions | 33.8 | 11.0 | | 5.8 | | |
| Gourdon 1e15, G cycles (s) | 5.50 (1.10) | 5.04 (1.01) | 4.74 (0.95) | 3.66 (0.73) | 1.50 | 1.30 |
| Gourdon 1e16, G cycles (s) | 22.63 (4.53) | 20.86 (4.17) | | 14.87 (2.97) | 1.52 | 1.40 |

The sieve reaches the gate. Gourdon's rest: `countAt` 37% of cycles, the counted cull 18% (two read-modify-writes a cull), `muChunks`.

## 4. Planned compiler rules (extensions of PT-1's StrideGuard, proved by its checker; FICUS_NO_VECLOOP=1 turns them off)

- **R1 flipped exit:** `if x < e then T else X`, all self tail calls in T, is the up loop `x >= e -> X`.
- **R2 followers:** an Int parameter f passed on as `f + s` (the counter's step) may stand for the counter in an index. Entry
  `0 <= f <= x`: then `f <= x < e` every turn, PT-1's bound `((a*(e-1)+c) >> k) < len` covers it, `f + s` cannot wrap.
- **R3 counters by 0 or 1:** g passed on as `g + d`, every result of d the literal 0 or 1: at most `e - x` turns, so entry
  `0 <= g <= 2^56` and `g + (e - x) <= len` bound the index g.
- F then reads no length; a rule to keep the length in a local is not needed here.
