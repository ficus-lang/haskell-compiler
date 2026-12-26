# GG-1: four rules for Gourdon's hot loops (perf/gg1)

GOURDON-GAP's hand edits, by the compiler. Each rule applies only inside a stride guard's fast loop F (PT-1,
VEC-LOOP), and StrideGuardCheck checks all of them. `FIRMIANA_NO_STRIDEGUARD=1` turns all four off. With the four switches off,
CountSplit's C is byte-identical to VEC-LOOP's.

| rule | module | switch |
|---|---|---|
| 1 inline small non-recursive leaves (at most 48 nodes, 6 deep) | LeafInline | FIRMIANA_NO_LEAFINLINE |
| 2 unsigned `//`, `remainderBy`, `modBy` by a literal, operand proved >= 0 | QueryBound | FIRMIANA_NO_UDIV |
| 3 unroll by 4 an up loop whose body is its exit test (turn at most 48 nodes) | Unroll | FIRMIANA_NO_UNROLL |
| 4 drop a bounds test that an interval of the index proves | QueryBound | FIRMIANA_NO_QUERYBOUND |

**Ranges (rules 2 and 4).** Each Int gets an interval and a symbolic upper bound (sup). They pass through helpers (8 deep), struct
fields, `if` narrowing, arithmetic, division, shifts and sized conversions.

The steady atoms that a range uses add `0 <= a` and `a <= 2^56` to the entry condition. A removed test adds
`FMN_VECTOR_LEN(v) > sup`.

Word64 division by a divisor not proved >= 1 is loose; bound tests refuse loose ranges. The source keeps
its tests.

The checker recomputes facts and bounds; five new mutations.

**GG1-FP (23 Dec).** A claim with bound tests is used only where the loop has no claim without the ranges: the added term
`length > sup` can fail on a call that the other terms accept (RevNames `renamed` reads at `v[length]` in every turn), and the whole
fast loop was lost. Still open: the facts of an unsigned division (`0 <= a <= 2^56`) can do the same for a negative or very large `a`.
Removing that needs a second fast loop (the plain one) behind the ranged one.
Open item GG1-LOOP2: built only if a real program loses a loop; the strideguard case U1DivLoss shows the loss.

## Results

Gourdon 1e16, 5 rounds, median; load 1.4 (nq running).

| build | G cycles | Ginstr | s | x LLVM |
|---|---|---|---|---|
| Haskell LLVM | 14.88 | 47.5 | 3.08 | 1.000 |
| off (= VEC-LOOP) | 20.63 | 76.6 | 4.22 | 1.386 |
| rule 1 | 18.93 | 64.3 | 3.86 | 1.272 |
| rule 2 | 20.18 | 69.6 | 4.13 | 1.356 |
| rule 3 | 19.45 | 72.3 | 3.97 | 1.307 |
| rule 4 | 20.58 | 76.6 | 4.19 | 1.383 |
| all | 17.73 | 57.8 | 3.61 | 1.192 |

Saved: rule 1 1.70 G, rule 2 0.45 G, rule 3 1.18 G, rule 4 none (same C as off); all four 2.90 G. At 1e17, all is 0.852x of
off. The six counts are right (sieve 1e9 to 1e11, Gourdon 1e15 to 1e17).

**The 1.10x gate is not met.** The 1.36 G that is left is about the query's two bounds tests (hand edit: -1.1 G). In `aLoop`
the index is `limit // p`, with p an element of the primes vector. Nothing proves p >= 2, so the only bound is the limit: loose,
and the tests rightly stay.

**Proposed (GG-2):** an entry scan for the minimum of the primes slice the counter covers, checked like the other facts.

## Tests

- strideguard: + `cases/Q1Query` (3 fast loops, taken 24 times, 72 faults rejected); gates.sh now expects >= 21 programs.
- bounds.py knows the new terms; run.py reads `static inline FMN_ALWAYS_INLINE` as `static`.
- bench/gg1: hand.py (the hand edits); mm.py (+ seconds, case s9).
