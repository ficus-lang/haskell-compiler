# RANGE-2: bounds checked once in a loop over a range (design; not built, waits for the planner)

**Measured** (12 Dec, `ficus-tools/range_checks_bench.py`, 10,000 elements in cache, `-O2`, GCC 16 / Clang 17, user cycles per element, best of
5, load 3 to 7). "checked": today's C. "guarded": the form below, made by patching the C. In `set` the write has a second test.

| loop | element | `0 .. length v - 1` | `0 .. 3 .. length v - 1` | `lo .. hi` |
|---|---|---|---|---|
| sum of `get`: checked | Int | 1.55 / 2.05 | 2.21 / 1.53 | 3.07 / 1.53 |
| guarded | Int | 1.02 / 0.51 | 1.30 / 0.78 | 1.07 / 0.38 |
| sum of `get`: checked | Word8 | 1.52 / 1.53 | 1.53 / 2.02 | 3.04 / 2.02 |
| guarded | Word8 | 0.44 / 0.76 | 1.24 / 0.76 | 0.44 / 0.76 |
| `set i (get i w * 3 + 1) w`: checked | Int | 4.06 / 3.05 | 2.39 / 3.87 | 3.03 / 3.03 |
| guarded | Int | 2.02 / 0.62 | 1.52 / 1.32 | 2.02 / 0.63 |
| same, checked | Word8 | 4.03 / 2.53 | 2.03 / 2.54 | 3.04 / 2.54 |
| guarded | Word8 | 0.13 / 0.08 | 2.02 / 1.84 | 0.09 / 0.08 |
| `acc * 31 + get`: checked = guarded | both | 3.0 / 3.0 | 3.0 / 3.0 | 3.0 / 3.0 |

Neither compiler removes the test in any of the 36 cells (seen in the instruction counts). Against `unsafeGet` alone the test of `get`
costs 0 to 383 %, above 5 % in 22 of the 24 sum and update cells and in none of the 12 cells whose body waits for its own last result;
without the tests Clang, and GCC for Word8, also vectorize. With 8 elements per loop (Int) guarded is 2 to 73 % faster, once 8 % slower.

**Rule.** A pass after `Hoist` and before the C generator (new module `Ficus.Mono.RangeGuard`) looks at each self tail loop of an `Iter`
copy whose state is that of `rangeCounted`/`rangeByCounted`: (k elements left, x, whole). If it tests `x` against the length of a vector
`v` (`get`, `set`, `update`, also by a literal offset `x + c`), it gets a second copy F of the loop without those tests, and at its entry
`if (k > 0 && !whole && 0 <= x && x < n && k - 1 <= (n - 1 - x) / step) goto F` (counting down: `x / -step`), with n the length; an offset
shifts both ends; several vectors give one condition. Otherwise the loop runs as today.

**Sound when**
1. *The indices are the range's:* x changes only by the state's step, one step per element (`filter` and `map` keep the state); the same
   variable is the index. A step known only at run time must also be tested for its sign; first version: literal steps.
2. *The length cannot change:* v is a parameter that the loop passes on unchanged, or the accumulator and each path passes on the result
   of `set`/`update`/`swap` on it (Hoist's family). `push`, `slice`, `append` or an unknown call on v: refused.
3. *No wrap:* after `0 <= x < n` every term of the condition is in 0 .. maxInt, and the last index x + (k - 1) * step is in 0 .. n - 1.
4. *Nothing to see:* a test that is always true gives the same value with or without it; an early exit only makes the guard stricter
   than needed. `-DFIC_CHECK` keeps testing the reads of F. `HoistCheck`'s style: the claims of F are verified by a separate checker.

**Code size.** One copy per loop: +50 to 390 bytes (GCC), +160 to 960 (Clang) in the loops above. Limits: innermost loops, at most 80
nodes (longer bodies gain little), never a loop that K4 has already copied; switch `FICUS_NO_RANGEGUARD=1`; a counter in
`FICUS_KNOWN_STATS`. C without such loops does not change. JavaScript: not applied.

**Not covered:** `x // 2`, an index from another vector, hand-written tail loops, nested loops with a product as index (`y * w + x`:
possible later, as an offset fixed in the inner loop). **Estimate:** 1.5 to 2 sessions. **Question:** build it, with literal steps only?
