# RANGE-2: bounds checked once in a loop over a range (the design; built by RANGE-3, see "As built" at the end)

**Measured** (12 Dec, `firmiana-tools/range_checks_bench.py`, 10,000 elements in cache, `-O2`, GCC 16 / Clang 17, user cycles per element, best of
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

**Rule.** A pass after `Hoist` and before the C generator (new module `Firmiana.Mono.RangeGuard`) looks at each self tail loop of an `Iter`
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
   than needed. `-DFMN_CHECK` keeps testing the reads of F. `HoistCheck`'s style: the claims of F are verified by a separate checker.

**Code size.** One copy per loop: +50 to 390 bytes (GCC), +160 to 960 (Clang) in the loops above. Limits: innermost loops, at most 80
nodes (longer bodies gain little), never a loop that K4 has already copied; switch `FIRMIANA_NO_RANGEGUARD=1`; a counter in
`FIRMIANA_KNOWN_STATS`. C without such loops does not change. JavaScript: not applied.

**Not covered:** `x // 2`, an index from another vector, hand-written tail loops, nested loops with a product as index (`y * w + x`:
possible later, as an offset fixed in the inner loop). **Estimate:** 1.5 to 2 sessions. **Question:** build it, with literal steps only?

# RANGE-3: as built

**Modules.** `Firmiana.Mono.RangeGuard` (after Hoist, counted builds only) changes no clone: it writes a claim per loop (`RangeClaim`, `mpGuards`).
`Firmiana.Mono.RangeGuardCheck` proves each claim from the loop's body alone and defines F (`fastBody`: a proved test is replaced by its true
branch, `set`/`swap` by `unsafeSet`/`unsafeSwap`). `Firmiana.Mono.CGen.RangeGuard` writes the condition. `RcCheck.rcCheck` runs the
checker and then checks the counts and Hoist's claims again with each F in the place of its loop. The pass asks the checker before it keeps a
claim, so what cannot be proved is refused, never an error for the user. F is a first `for (;;)` in the loop's own C function:
`int rg_fast = condition;`, then Hoist's `fmn_vector_own` (once, for both loops), then `if (__builtin_expect(rg_fast, 1)) { for (;;) { F } }`,
then the loop as it was. (Without the hint GCC puts F out of line and unaligned: 1.0 to 2.0 cycles for the same instructions.) (Until the review F was a second function entered by `return f12_name_rg(..)`, which cost a second frame of the C stack in a recursion
through a function argument: 22 to 30 % fewer levels on WASM, gcc -O0 and TinyC; review S1.)

**Loops that a call can come back to** (`Firmiana.Mono.Reenter`, counter `comes-back`). One function was not enough for S1: a function with two loops has
a larger frame than one with a single loop, also where the C compiler had already inlined F (WASM: 1,806 levels in both forms, 2,323 without the guard).
So a loop whose body calls an unknown function, or a function from which an unknown one or the loop itself can be reached, gets no fast loop. It gains
little there: with a function value called in each turn the guard saved 0 to 3 % in three of four loops, 19 % in one (Clang, `set i (f (get i w)) w`).
In a recursive function with a loop of its own, which the C compiler may inline, the levels are equal with and without the guard on WASM, gcc -O0, gcc -O2
and TinyC; with clang -O2 the frame grows from 64 to 80 bytes (13.4 instead of 16.7 million levels).

**Tail positions** (review S2). `Firmiana.Mono.Tail` has the one list of the positions from which a self tail call is a jump. `RangeGuardCheck`,
`HoistCheck` and `Hoist` read it, and the C generator (`genRet`) asks it before it writes a jump: a jump that is not in the list is an internal
error, not C for which nothing was proved. `RcCheck.tailCheck` keeps its own walk and reports a position that it does not know.
`FIRMIANA_TAIL_MUTATE=MDrop` (or another node) takes an entry out of the list, for the test.

**Which vectors** (review S3). A vector is claimed for the tests whose every index is the element plus a literal. `swap i (n - i) w` gives no claim
for w and leaves the claim for another vector alone.

**The five points**

1. *Offsets.* A claimed offset c is at most 2^31 either way; a greater one is refused. The condition compares x with `-c` (a literal) and
   `len - c`. A length is the size of memory in use, far below 2^62, so neither wraps. The loop's own `x + c` cannot wrap for an x that has
   passed. `top - 1 - x` is computed only after `low <= x && x < top`, `k - 1` only after `k > 0`.
2. *Counting down.* The step must be in `-(2^63 - 1) .. 2^63 - 1` and not 0, so its negation exists. The count test is `k - 1 <= (x - low) / -step`.
3. *Sized index types.* The condition's x is the type's `toInt` of the state's element, as in the body. A loop index of an unsigned type
   must also be `>= 0` (this keeps a Word64 of 2^63 and above out). For types below 64 bits the last element must also be inside the type
   (`k - 1 <= (max - x) / step`), so the type's own addition does not wrap.
4. *Yielding.* The generated C has no reduction counter and no yield or kill point inside a loop, with or without this pass: the
   scheduler counts its own steps (runtime/), and a fused loop runs inside one. So F has nothing to count. If such points are added to the C
   generator's loops, F gets them too, as it is made by the same function from the same body. A stop between two turns is harmless: F's
   state is the original's (k, x, whole), and the proof holds at the head of each turn.
5. *Counts.* F keeps every dup, drop, `fmn_vector_own` and unique test. `unsafeSet` is `set` without the range test: same unique test, same
   slow path. The tests compare the totals (allocations, dups, drops, updates in place, copies) of the program with and without the pass.

**Names.** Claims are by name. A name may be bound more than once only by `let`s of the same expression (what `Iter.filter` makes);
other repeated names are never looked through.

**Refused** (counters `range-guard-refused-..` of `FIRMIANA_KNOWN_STATS`, the loop then runs as before): `step` (not a literal, callers with
different literals, 0, no negation), `offset` (above 2^31), `vector` (no tested vector keeps its length: `push`, `slice`, `append`, an unknown
call), `comes-back` (above), `index` (a `swap` with an index that is not the element plus a literal), `inner-loop` (has a loop inside), `size` (F above 80 nodes), `copied` (K4 has copied the loop), `names`, `dispatch` and `hoist` (the claims of
Hoist do not fit), `check` (the checker says no; not seen). When one vector is refused and another is not, only the tests of the second go.
**Not counted, no test in the loop:** a `get` or `update` that the compiler left as a call (`Vector.get i v == Nothing`,
`update` of strings with a function that captures): its test is in the other function.

**Switches.** `FIRMIANA_NO_RANGEGUARD=1`: the C is that of the compiler without the pass, byte for byte (RANGE-3: elmficRANGE2; after the review: elmficINTEG9). `-DFMN_CHECK`: F's reads and writes test their index and abort.
`FIRMIANA_RC_MUTATE=gN`: the N-th wrong claim or changed body, which the checker must reject.

**Tests.** `firmiana-tests/rangeguard` (gate step `rangeguard`); the tests of the soundness review (docs/notes/RANGE-3-REVIEW.md),
`firmiana-tests/range3r` (a part of them is the gate step `range3r`).

**Speed** (12 Dec, after the review, `firmiana-tools/range_checks_bench.py`, as the first table; GCC / Clang, load 3 to 4; checked = `FIRMIANA_NO_RANGEGUARD=1`,
guarded = the compiler's own C):

| loop | element | `0 .. length v - 1` | `0 .. 3 .. length v - 1` | `lo .. hi` |
|---|---|---|---|---|
| sum: checked | Int | 1.52 / 2.01 | 2.02 / 1.52 | 3.02 / 1.51 |
| guarded | Int | 1.01 / 0.38 | 1.22 / 0.76 | 1.02 / 0.38 |
| sum: checked | Word8 | 1.52 / 1.52 | 1.50 / 2.02 | 3.01 / 2.01 |
| guarded | Word8 | 0.43 / 0.75 | 1.51 / 0.76 | 0.43 / 0.76 |
| `set`: checked | Int | 4.19 / 3.16 | 2.39 / 4.05 | 3.06 / 3.06 |
| guarded | Int | 2.19 / 0.65 | 1.44 / 1.23 | 1.20 / 0.62 |
| `set`: checked | Word8 | 4.03 / 2.53 | 2.07 / 2.60 | 3.06 / 2.54 |
| guarded | Word8 | 0.09 / 0.08 | 1.01 / 1.85 | 0.09 / 0.08 |
| `acc * 31 + get`: both | both | 3.0 / 3.0 | 3.0 / 3.0 | 3.0 / 3.0 |

Against F as a function of its own (elmficRANGE3): GCC faster in `set` (Int `lo .. hi` 2.06 to 1.20, Word8 step 3 2.05 to 1.01), slower in one cell (sum, Word8,
step 3: 1.24 to 1.51, the same five instructions laid out in two pieces); Clang equal.

**Code size** per loop: -8 to 391 bytes of text (GCC), +176 to 1008 (Clang); the sum over the 18 loops went from 2159 to 1985 bytes (GCC) and from 5488 to
5440 (Clang) with F in the loop's own function.