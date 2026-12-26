# PERF-cps: why translated code is slower than Haskell

Written for: the user and the sessions that will do the slices. Branch `perf/cps` (feat/t5-rules3 `4b3d0923` + integ/dec12c `ff8037e1`), compiler `elmficINTEG10`.
Measurement only: nothing in the compiler, the runtime or t5 is changed.

**Answer.** Closures are not the main cause. The parser is: 12 times slower than Haskell, because every step is a `Task` for the scheduler and because types with one constructor (`Parser`, `Pos`, `Cursor`) are
heap objects. Without these two it needs half the instructions, and the program gets smaller. The second also speeds up user programs.

Program: the pilot P-result, split by `firmiana-tools/t5/perf/phases`. Gi and Gc: 10^9 user instructions and cycles. Instructions repeat to 1%, cycles only to about 15% (the queue was running). A round is one more pass.
B, D, E, B with C, and the variant of section 4 printed the same 571,507 lines as Haskell; for A alone, C alone, F and G only the totals were compared.

## 1. Where the time goes

Whole corpus (584 projects), CPU seconds for one pass and cycles for each further one:

| Phase | Haskell | Firmiana | Haskell, round | Firmiana, round | Ratio |
|---|---:|---:|---:|---:|---:|
| Interfaces | 3.7 s | 5.3 s | 7.3 Gc | 29.6 Gc | 4.1 |
| **Parser** | 2.1 s | **12.1 s** | 5.0 Gc | 58.7 Gc | **11.7** |
| Environment | 1.3 s | 4.8 s | 1.5 Gc | 3.1 Gc | 2.1 |

- **Interfaces:** only 1.8 times the instructions. The rest is cache misses, 45% of them in `fmn_free_slow`, which walks each table (up to 2 million objects) to free it.
- **Parser:** `fmn_free_slow` 43%, `fmn_alloc` 10%, `fmn_sched_enqueue` (the scheduler) 7%. No cache or branch problem: many objects.

## 2. Closures

40 projects. The `Result` column is one round over 70,866 patterns and types (it contains the `State` monad of `Canonicalize.Kind` and the test's own copies).

| | Parser, per token | `Result`, per pattern or type |
|---|---:|---:|
| Closures made, Firmiana | 53 | 17 |
| never called / once / more often | 30% / 70% / 0% | 13% / 85% / 3% |
| Calls from a place with one target | 14% | 19% |
| Closures made, Haskell | 17 | 7 |
| Calls known to GHC | 69% | 80% |
| All objects, Firmiana / Haskell | 233 / 40 | 49 / 26 |

GHC removes about two closures of three by inlining `>>=` and keeps the rest. What it does not have are the other objects: of the parser's 70.8 M allocations, 18 M are `Task` objects, 19 M come from one-constructor types, and
9 M are boxes of other records (mostly `State`, whose five fields are five references in Firmiana and none in Haskell).

## 3. Remedies

Parser per round unless noted; Haskell: 0.49 Gi. Machine code of the baseline: 2.49 MB.

| Remedy (experiment) | Instructions | Cycles | Allocations | Code | Risk to counts |
|---|---:|---:|---:|---:|---|
| Baseline | 7.13 Gi | | 70.8 M | | |
| A. One-constructor types erased (`.fmn`) | -20% | -24% | -24% | -8% | low |
| B. A, and no `Task` in the parser (`.fmn`) | -49% | -41% | -56% | -23% | none |
| C. `Known` limit 32 -> 1000, alone | -4% | 0 | -4% | **+62%** | none |
| C, against B | -11% | -9% | -12% | +16% | none |
| D. `>>=` written out in `Expression.term` only, against B with C | -15% | -11% | -17% | 0 | low |
| E. Closures on the stack, 8 places (C; canonicalize round) | 0 | 0 | -5% | 0 | **high** |
| F. Allocation inline, without the two counters (C) | -14% | -6% | 0 | **+24%** | none |
| G. Free path unrolled by field count (C) | -1% | 0 | 0 | 0 | low |

**A, erasing.** `type T = C x` is represented as `x`. Elm does this with `--optimize`; Firmiana does not. The same for `Result`, `State` and the bytes `Decoder`: canonicalize round -22%, interfaces -9% instructions.
The counts follow the class of the field, which the Rc pass handles already. To watch: `Debug.toString`, C code that takes such an object apart, a type that contains only itself.

**B, no `Task`.** Haskell's parser is in `IO` only to read a raw buffer. In Firmiana the buffer is an ordinary value.

**C, specialising on known functions.** `Known` makes at most 32 copies of a function. In this program 1,424 requests for `chain`, `map` and the like were refused. While a `Task` hides the continuation, more copies do not help.

**D, inlining `>>=`.** By hand: `term` takes the state as an argument, as GHC makes it. The same in `Canonicalize.Type` and `.Pattern`: -12% after erasing. The rule: a function that returns a function on every path takes its arguments too.
Risk: a partial application called twice would repeat the work before the inner function; only bodies without such work qualify.

**E, the stack.** Only 0.1% of the parser's closures die in the function that made them, none of the interfaces', 14% in the round. Every free pays one more test, and a missed escape corrupts memory.

All of A, B and C on the whole corpus: parser 58.7 -> 33.9 Gc per round (27.7 with D), so 11.7 -> 6.8 (5.5) times Haskell; reading and one round 21.3 -> 14.9 s (Haskell 4.1 s).

**Open.** After A to C, a third of the parser's allocations are boxes, mostly of `State`: a record is packed again each time it goes through a closure or into a result.

## 4. Possible names

Firmiana makes the list for every "not found" error. Smallest fix, in the Haskell source (T5-A7): `PossibleNames` holds a function of `()`. Four places: the type, its one reader `notFound`, and the two `toPossibleNames`. No new t5 rule.
Measured in `.fmn`: rounds with errors **-54% instructions** (4.02 -> 1.85 Gi), 6.9 -> 3.2 times Haskell, same texts. The error then holds the environment's tables until it is printed.

## 5. Order

| | Slice | Where | User programs too? |
|---|---|---|---|
| 1 | Possible names as a function | Haskell source, 4 places | no |
| 2 | Parser without `Task` | t5 rule and parser kernel (the parser pilot's session) | no |
| 3 | Erase one-constructor types | compiler, C output | **yes** |
| 4 | `Known` limit by growth of the program, not 32 per function | compiler; after 2 and 3 | yes, larger ones with many combinators (not measured) |
| 5 | Functions that return functions take their arguments | compiler | **yes**, state and parser style (not measured) |
| 6 | Measure: keep the box of a record | compiler | probably |

Slice 3 on an ordinary program (a small parser of sums, with and without its wrapper type): **-23% instructions, -15% cycles, -26% allocations, 16% less code**. `type Id = Id Int`, parsers, decoders and generators all have this shape.

Not recommended: stack closures, the allocator changes, and a higher `Known` limit before slices 2 and 3.

**Decision for you:** slice 3 changes how values are represented, so it touches what C code sees through the FFI.
