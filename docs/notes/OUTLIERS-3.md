# OUTLIERS-3: six more programs (21 December 2026)

Compiler `bin/elmficINTEG27b` (c7768bc0), GCC -O2. **For diagnosis, not publication:** the machine was in use. Figures are user cycles (G), one
thread, pinned, one run at a time, the lowest of 2 to 5. Cycle differences below 4% are noise. Every variant
printed the same output as the original. Sizes: fasta 5 M, k-nucleotide 1 M, nqueens 12, fannkuch 10, binary-trees 18,
spectral-norm 2000.

In `bench/outliers3/`: the edits of the C (`hand-edit.py`), scratch ports (`ports.patch`), one folder per repro.

| program | cycles, instructions | references: cycles, instructions | port or library | generated code, runtime | SIMD | unproven |
|---|---|---|--:|--:|--:|--:|
| fasta | 1.66, 5.12 | C 0.49, 0.57; Haskell 1.50, 1.67 | 60%: characters go through lists | 19% of it: `List.reverse` copies | 0 | 10% |
| k-nucleotide | 1.65, 3.31 | C 0.80, 2.48; Rust 0.51, 1.79 | 47%: `modBy` for masks, two tables | 21% instead: `modBy` 12%, range checks 11% | 0 | 0 against C |
| nqueens_functional | 1.12, 3.80 | Koka 0.38, 0.68 | 67%: vectors where Koka has lists | 16% instead: `Vector.slice` | 0 | 0 |
| fannkuch-redux | 0.74, 2.29 | Haskell 0.62, 1.04 | 0% alone | 3%: range checks; 12% with `Word8` elements | 0 | 5% |
| binary-trees | 1.22, 4.11 | C 1.01, 2.97; Rust 0.74, 2.85; Haskell 0.82, 3.66 | 43%: the references' arenas | 13% instead: typed drop 7%, counters 5% | 0 | 0 |
| spectral-norm | 0.79, 3.45 | C 0.44, 0.97; Haskell 0.73, 2.56 | 0% | 6%: a test and a range check in the loop | 22% | 17% against C |

Shares are of the Firmiana time. "Of it" and "instead" overlap with the port column: do not add them.

## Evidence

**fasta.** Hot: `random` 66%, `fmn_free_slow` 24%. Each letter becomes a list cell, `List.reverse` copies the list, `String.fromList` reads it, and
both lists are freed. Reversing in place: 1.34. Writing the letters to a buffer: 0.66. At full size: 8.3, 6.7, 3.3; C 2.4. The best port
possible today (`Vector.push`, then `toList`) gives 15%.
*Not a cause:* the table of 4-byte letters. 35% of the samples of `random` are at its load, but a byte table gains 3%, within noise.

**k-nucleotide.** Hot: `table` 86 to 90%. The port takes every remainder with `modBy`, a 64 bit division; the moduli are powers of two, so
`Bitwise64.and` does it: 1.65 to 1.01. Key and count in one vector: 0.88. At full size: 33.9, 19.2, 18.1; C 19.5.
With the port unchanged: a power of two test in `fmn_modby` 1.46, no range checks in the table 1.47, both 1.31.

**nqueens_functional.** The port follows Morphic, which copies vectors; Koka shares list tails. Koka's program written in Firmiana
(`nql` in the patch): 0.37, Koka 0.38. In the vector port `fmn_vector_slice` is 42%;
making the common case (one owner, scalars, from 0) inline gives 0.94. `safe` reading by index gives 0.41.

**fannkuch-redux.** Most of the untraced 13% is traced: Haskell has byte elements and no range checks. Either alone does little (checks 0.72,
bytes 0.76), both give 0.65, like the same loop in plain C with bytes (with 8-byte elements 0.72).
The last 0.03 is unproven; Clang gives 0.68.
*Not causes:* the copy loop, the rotate loop, and flipping when the first element is 0 (Haskell skips it).

**binary-trees.** Hot: `make` 33%, `fmn_free_slow` and its stack 37%, `check` 26%. Nodes from an arena that is reset after each tree: 0.69 (C and Rust
use arenas). The gap is the price of freeing cells one by one. A drop written for `Tree` 1.14, no allocation counters 1.16, both 1.06.
*Not a cause:* the second walk. A `check` that frees as it reads is 10% slower.

**spectral-norm.** 98% in `rows`: 4.9 cycles an element, the rate of one scalar division. Two divisions at a time (SSE2), added in the
same order and so with the same bits: 0.57. The C also uses AVX, probably the remaining 17% (unproven). Haskell is scalar too.

## Findings 1 and 2

**Finding 1 (nested patterns): no.** `-DFMN_STATS` counts no reuse and no missed reuse in any of the six, and `FIRMIANA_BORROW_REUSE=1` leaves
their C unchanged (it does change rbtree's). fasta has a related gap that neither fix covers: `List.reverse` is `foldl` with a call of `cons`,
on a borrowed list, so no function sees both the old cell and the new one.

**Finding 2 (16-byte loads): no.** No hot function has a sampled 16-byte load, and `-fno-tree-slp-vectorize` leaves the instruction counts
unchanged, with no gain outside noise. The counter of blocked loads (`ls_bad_status2.stli_other`) is high in fasta and
nqueens, but removing two thirds of the events in fasta (the allocation counters) gains only 1%.

## Requests, by gain summed over the six programs

Repro figures are before, after the hand edit.

1. **A string builder** (library): `String.fromVector`, or a `Vector Char` that becomes a string. fasta 60%. `string-of-chars` 0.71, 0.30.
2. **Range checks that loops prove** (request 6 of PERF-OUTLIERS; PT-1). k-nucleotide 11%, fannkuch-redux 3%, or 12% with a `Word8` port.
   `bench/notes/repro/vector-bounds`, measured there, not again.
3. **Two divisions at a time**, additions in order. spectral-norm 22%. `divide-lanes` 0.20, 0.12. SIMD: a design question for the user.
4. **`List.reverse` in place** when the list has one owner. fasta 19%, nothing after request 1; but most Elm code builds lists this way.
   `list-reverse` 0.48, 0.34.
5. **`Vector.slice 0 n` inline** for one owner and scalar elements. nqueens_functional 16%. `slice-unique` 0.79, 0.52.
6. **`fmn_modby`: test for a power of two.** k-nucleotide 12%. `modby-power` 0.74, 0.36. Cost for other moduli: not measured.
7. **A drop per type** instead of `fmn_free_slow`. binary-trees 7%. `tree-drop` 0.75, 0.71.
8. **Allocation counters only with FMN_STATS or FMN_DROP_ALL** (`fmn_host_rx.c` reads them too). binary-trees 5%, elsewhere noise. `tree-drop`: no gain alone, 0.70 with 7.

Ports to change, for the bench session: k-nucleotide (`kn2`). A list version of nqueens_functional belongs beside Koka as a row of its own.
