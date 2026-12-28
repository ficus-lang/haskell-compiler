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
four times its length: a view that takes over its text's block keeps the block while it is a quarter of it or more (STR-4-REVIEW,
finding 3; `fmn_sg_open`), and nothing gives the rest back until the text is copied.

## STR-3 invariants that change

- **1:** `nptr` 0 has `data == bytes`, *or* room.
- **6:** the text never changes *while anyone else can see it*.
- **10:** the cache never holds a string that is being changed.
- **11:** a pointer is valid while the string is held *and not consumed*: growth may move the text.
- **Limit 3:** `s ++ ""` need not allocate; the quarter rule keeps its promise.

Invariant 3 stays: a view's count on its parent blocks growth.

## Slices

1. **Runtime (built, 27 Dec).** `fmn_strgrow.h`, emitted only by programs that call it; `fmn_strgrow_us.h` (`String.cons`) is tested and not emitted. Threads: a
   shared string never has one owner, so it is copied; a cell that crossed to another thread does not use its slack; `realloc` tells the
   owner count.
2. **Rc pass (built, 27 Dec).** `Rc/StrGrow.hs` chooses `append_l`, `_r` or `_lr`; `StrAppend.hs` has the names and the switch
   `FIRMIANA_NO_STRGROW=1`. New against the design: `LeafSplit` counts a field in `++` as consumed. Without that,
   `{ r | a = r.a ++ x, b = r.b ++ y }` copied `a` at each step, because `r` was still alive.
3. **Ownership (built in a narrow form, 27 Dec, branch perf/str4c).** `BorrowGrow.hs`: a String parameter that the result appends to or
   prepends to, or a list that the result joins, is a candidate for ownership; `Borrow.hs` owns it when some call passes a value that dies
   there (the caller rule of REUSE-2 2c), so a function whose callers all keep the string stays as it was. `String.join` consumes a list that
   dies in it (`fmn_strgrow_join.h`; `String.concat` is a join): a string that is at least half of the result takes the others in, at any place among
   the first eight cells of the list. Switch `FIRMIANA_NO_STRGROW_PARAMS=1`: the C of the self-hosted compiler is then that of slice 2.

4. **Tuples and records (built, 27 Dec, branch perf/str4d).** The parameter may be a tuple, a triple or a record of which the result appends to a
   part: `\x ( s, n ) -> ( s ++ x, n + 1 )`, also with `case` or `let`, and through a named function that gets the tuple or its parts.
   - Why a record worked: only the *update* `{ r | s = r.s ++ x }` did, because an update consumes its record. A record literal or a record
     pattern in the same fold was as quadratic as the tuple.
   - Why the own loop worked: a self tail call owns its accumulator already. Only a loop through a step function copied.
   - The change is in `BorrowGrow.hs` alone: such a struct parameter is a candidate too, under the same caller rule. The Rc pass then takes
     the struct apart (`MUnpack`), as for the update; no new node, no change of RcCheck.
   - Also new: a parameter that goes on to a candidate of another function (`\x acc -> step x acc`), found in rounds.
   - Switch `FIRMIANA_NO_STRGROW_PARTS=1`: the C of the self-hosted compiler is then that of slice 3.

Linear after slice 2 (200,000 steps cost at most 2.0 times the instructions of 100,000): append, prepend, both ends, a record with one or
two String fields, `s ++ s`, an operand that is a view of the other (both sides), a second owner now and then, `endsWith` or `right 1` then append.
Linear after slice 3 as well: `acc ++ x`, `x ++ acc` and both in a fold, also with an arm without `++` or in a named function; `String.concat`
and `String.join` with the accumulator first, last or in the middle. After slice 4: the same inside tuples, triples and records.

Still quadratic:

- the text is read *after* the append in the same expression: `( s ++ x, k + String.length s )`, also without a tuple:
  `loop (n - 1) (s ++ x) (k + String.length s)`. `ReadOrder` runs before the Rc pass chooses the consuming `++`, so it sees no reason to move
  the read. `( k + String.length s, s ++ x )` is linear;
- `( Tuple.first acc ++ x, Tuple.second acc + 1 )`: `Tuple.first` returns a second owner;
- a tuple in a tuple, `( ( s, k ), m )`: the inner one is a heap cell;
- an alias on the tuple, `step x (( s, k ) as p)` with `p` used in another arm: `s` stays lent by `p`, so it is written in front of `x` at
  every step (STR-4-REVIEW, finding 4);
- `String.cons`, Dict.update, an accumulator behind the eighth element of a list, an old string kept at *every* step (by design).

| 40,000 steps, ms, whole process, beside another job | slice 2 | slice 3 |
|---|---|---|
| `acc ++ x` in a fold | 289 | 5 |
| `String.concat` | 1,122 | 5 |
| `String.join` | 1,059 | 7 |
| `( s ++ x, n + 1 )` | 523 | 560 (linear after slice 4, below) |

| cost of slice 2 | instructions |
|---|---|
| wordfreq | +0.14% |
| short strings only | -1.1% |
| self-hosted compiler on its own source, same C | +0.16% |
| lisp, calc, unify, parse_json, n-body | 0.00% |

The compiler's cycles: `bench/strgrow/time.sh` (6 layouts, through nq). A first look with 2 layouts: -5.7%, spread 2.5%.

| cost of slice 3 against slice 2 | instructions |
|---|---|
| self-hosted compiler on its own source, same C | +0.02% (370.73 to 370.80 G) |
| wordfreq | 0.00% |
| lisp, calc, unify, parse_json, n-body | 0.00% |

| cost of slice 4 against slice 3 | instructions |
|---|---|
| self-hosted compiler on its own source, same C | +0.01% (370.82 to 370.84 G) |
| wordfreq (the same C) | 0.00% |

40,000 steps, ms, slice 3 to slice 4: `( s, n )` with `case` or a pattern 396 to 6, a triple 210 to 6, a record literal 208 to 6, a loop through a step
function 214 to 4.

The first `join` walked its whole list to find a long string: +1.03% on wordfreq (`concat` of 400,000 short strings). Hence the eight cells.

## Tests

- `runtime/test_strgrow.c`, `test_strgrow_mt.c`: random operations against copies, work per byte, `right 300`, strings that cross threads: gcc,
  ASan/UBSan, FMN_DROP_ALL, ThreadSanitizer, wasm32, Windows (llvm-mingw, wine). `firmiana-tests/strgrow/faults.sh`: ten planted faults, all
  found.
- Gate step `strgrow`: 47 loops and 52 single calls equal to Elm's in twelve builds, the growth limit for forty loops, quadratic with the switches.
- `FIRMIANA_RC_MUTATE=bK` (`Rc/MutateGrow.hs`) and `eK` (`Rc/MutateGrowOwn.hs`, the ownership of slices 3 and 4: signature, function, caller, join, the place where
  a struct is taken apart): 377 `e` faults in `strgrow`, all rejected by RcCheck.

## What a soundness review must attack

The places where a wrong answer frees a string too early, changes a text that someone else sees, or loses a count. Rules that only choose
(`BorrowGrow.hs`, `LeafSplit.hs`) cannot do that: the counts follow from the signatures and `RcCheck` checks them. The runtime has no such check.

1. **`fmn_sg_unique`: "count 1 or 2 with the cache" means one owner.** Find a holder without a count: a borrowed parameter whose caller passed
   its only count to a sibling argument (`f s (s ++ x)`), a captured variable of a twin, a C local across `fmn_ap`, a `MOwn` view.
2. **The order of evaluation.** `s ++ f s` and `String.join s [ s, x ]`: the reader must have its count before the consumer runs, also after
   `ReadOrder`, `Inline`, `ListFuse` and `NestRead` have moved things. `growCall` asks about the operands as they are in the Rc pass.
3. **`growCall`'s test itself** (`dies`): a field of a struct variable that dies, with another field of it in the other operand; a pattern
   variable that is lent, not owned; a value that `staticValue` does not know as static.
4. **Views.** A view that takes over its parent's block cuts the parent's text. Is the count of the parent really the view's? Attack with two views
   of one text in one `join`, the separator being a third.
5. **`fmn_us_join_r` takes a string out of a list and puts Nil there.** Every cell up to it must have one owner: a shared tail behind the
   string is allowed, one before it is not. Then the list is dropped with a cell that is not a String: does any specialized drop of
   `List String` read the element?
6. **RcCheck trusts `kernelSig`.** It sees letters, not that `append_l` changes its operand. Is there a kernel that returns a borrowed String
   (`kernelResultBorrowed`) or keeps a `data` pointer over a call of user code (`String.foldl`, `any`, `map`, regex, parser)?
7. **Threads.** A count of 1 read by a thread that is not the owner; `realloc` of a block that crossed; the slack of a cell that crossed;
   the cache of another thread.
8. **C functions** (sync and async externs) that keep `data` after the call: forbidden before, but it fails sooner now.
9. **`appendable` and `Program`-level values**: `++` specialized to List must never reach `isStrAppend`; a top level String is immortal.
10. **Structs taken apart (slice 4).** An owned tuple gives `++` one part and must drop or hand on each of the others, on every path: an arm that
    returns the tuple whole, one that uses no part, a part bound twice (`( s, k ) as p`), the same text in two parts (`f ( s, s )`, where each has a
    count of its own), two parts in one `++`. The struct is a C value: does a copy of it stay in a C variable after `MUnpack` and get
    dropped (`tail1`, `s0`, `v_rc_…`)? Also a struct in a struct (`FMN_TAG_BOX`), and the versions of RecAbi and Unbox, which pass its fields apart.
11. **The caller rule and closures (slice 4).** More functions own a struct now. A function that is also used as a value must have one convention
    for `fmn_ap`, the typed closure entries, `Twin` and foldl's own copy: attack a step function that is passed, partially applied and called.
12. **Work, not soundness:** slides, the quarter rule and growth mixed by an adversary; 2 `len` + 2 `need` overflow on wasm32.

Tools: `FIRMIANA_RC_DUMP=Name.` prints the counts of a function; `FIRMIANA_NO_STRGROW=1`, `_PARAMS=1` and `_PARTS=1` give three references for
differential runs; `FMN_DROP_ALL` and ASan with `FMN_NO_POOL` see an early free, the pool hides it.
