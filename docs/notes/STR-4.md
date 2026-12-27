# STR-4: strings built in a loop

27 December 2026, branch design/str4 from perf/nest1 `5ba440dda`. Design and a trial by hand; the compiler is unchanged.

## Recommendation

**Build (b): growth in place, with room at either end, for an operand of `++` that dies in the call.** Do not build ropes.

| | (a) room at the end | (b) room at both ends | (c) ropes |
|---|---|---|---|
| append; string in a record | linear | linear | linear |
| prepend, `String.cons`, both ends | quadratic | linear | linear |
| `String.concat [ acc, x ]`, `join` in a fold | linear | linear | only if both build ropes |
| a read of the text at each step (`endsWith`) | linear | linear | **quadratic**, also in Elm |
| string in a Dict (`Dict.update`) | quadratic | quadratic | linear |
| old string kept by a second owner | quadratic | quadratic | linear |
| threads; C FFI, WASM host | unchanged | unchanged | flattening needs a lock; flatten before each call |

- Ropes put a test at every read of `data` (about 200 lines of the runtime).
- (b) is about 25 lines more than (a), none on the path of short strings.
- Dict needs slice 3 of NEST-1 first: the tree holds the string while the function runs.

## How it works

- **Which strings.** From 216 bytes (above the pooled cells) a consumed operand with count 1 gets room for its own length once more. Below
  that, an append uses the bytes left over in its cell, or copies.
- **Layout.** `nptr` 0 and `data != bytes` means room: `bytes` starts with the capacity, the text lies anywhere behind it.
- **Room at the wrong end.** The text slides to the middle if the free space is at least half its length, else it gets a new block.
- **Views.** A view takes over its text's block when both have one owner, so a queue (`dropLeft 1 s ++ x`) is linear. A view of less
  than a quarter of the block is copied: `right 300 text ++ ""` must let the text go.
- **Position cache (index, uncons).** Its count is not an owner: it lets go before the text changes.
- **Never changed:** literals, anything with a second count, programs without counts.

**Compiler.** `withCall` (`Rc/Walk.hs`) knows which operands it drops after the call. If an operand of `++` is among them, the drop goes and
the kernel becomes `append_l` (signature `ob`), `append_r` (`bo`) or `append_lr` (`oo`). Borrowed operands cost nothing new.

## Measured

Trial: `runtime/fmn_strgrow*.h`; a script made the compiler's change in the C of elmficNEST1. For `concat` the accumulator is
also owned, by hand (slice 3). 40,000 steps, ms, whole process:

| loop | today | trial | Elm on node |
|---|---|---|---|
| append | 364 | 3 | 32 |
| prepend | 361 | 3 | 32 |
| `concat` or `join` in a fold | 761 | 4 | 1,901 |
| record field | 357 | 2 | 36 |
| `endsWith`, then append | 365 | 3 | 3,121 |
| Dict | 170 | 169 | 35 |
| two owners | 314 | 308 | 30 |

200,000 appends: 9 ms (today 12.1 s).

| cost | instructions | code |
|---|---|---|
| wordfreq | +0.13% | +2.0% |
| short strings only | -1.6% | |
| self-hosted compiler on its own source | +0.10% | -2.8% |

Outputs and peak memory are the same. The compiler's cycles: +2.7% and -2.2% in two pairs, undecided. A long string that is kept can hold
twice its length, like a Vector.

## STR-3 invariants that change

- **1:** `nptr` 0 has `data == bytes`, *or* room.
- **6:** the text never changes *while anyone else can see it*.
- **10:** the cache never holds a string that is being changed.
- **11:** a pointer is valid while the string is held *and not consumed*: growth may move the text.
- **Limit 3:** `s ++ ""` need not allocate; the quarter rule keeps its promise.

Invariant 3 stays: a view's count on its parent blocks growth.

## Slices

1. **Runtime**, 190 lines: the two files, the layout check; for threads the cache's thread local and the owner hook of `realloc`.
2. **Rc pass**, about 80: kernels, signatures, the choice, C generation, a switch. Most loops become linear. Cycles through nq.
3. **Ownership**, about 60: a parameter that `++` consumes in the result is owned (fold lambdas, `String.concat`); `join` consumes its
   list; NEST-1's read order knows `++`. Measure the compiler: callers may pay more counts.

## Tests

- `test_strgrow.c`: random operations against copies, work per byte, `right 300`. Passes with gcc, ASan/UBSan, FMN_DROP_ALL and wasm32;
  finds four planted faults.
- To do: threads, Windows, RcCheck mutations, `firmiana-tests/strgrow` as a gate step (against Elm, with a growth limit).

## What a review must attack

1. `s ++ s`, or an operand that is a view of the other: does the second use always have its own count?
2. The cache's release: is a count of 2 always owner plus cache?
3. A `data` pointer that a kernel keeps across a call of user code.
4. Threads (not tried): `realloc` of a block that crossed, another thread's cache.
5. C code that keeps the pointer after a sync extern: forbidden already, but now it fails sooner.
6. The bound on work when slides, views and growth mix.
