# H23: `Iter`, collectors, and fusion through specialization (design note, refreshed)

Branch `design/iter2` from `ficus` 29b17722 (refresh of design/iter be3c8329, 28 Nov). Scheduled by rev 556; T4 sharing by rev 557.
Tags: **[src]** source or merged note checked today, **[run]** measured (H15, 17 Nov, not re-run), **[assumed]**. No compiler change.

## 0. Summary

Decided 28 Nov (Q1 to Q8, kept): `type Iter s a = Iter s (Maybe Int) (s -> Next a s)` with `type Next a s = Yield a s | Skip s | Stop`,
a plain Elm module (Elm checks it, JS runs it, goldens from Elm); `Stream a` is its boxed form; `Step state a = Loop state | Done a` and
`Next` live in one core module `Step`; size hint `Maybe Int`; `fromIter` with an undetermined result is an error; rewrite rules refused
where `Debug.*` is reachable; Float ranges `lo + i * step` with a precomputed count, inclusive; gate `hamnthstream` (d) within 1.2 times the
direct loop at 10^6, 10^8 and 10^9 (10^9 in the night queue, memory recorded).

New in this refresh: section 1 (what changed in the compiler since 28 Nov), the HOIST rule for vector loops (section 4), the `..` range
operator for `.fmn` (section 6), the ITER-a to ITER-f slice plan (section 8) and new questions (section 9).

## 1. What changed since 28 Nov

| change | effect on this design |
|---|---|
| **Known pass** (`Firmiana.Mono.Known`, 939 lines **[src]**): W1 direct calls, W2 builder expansion, rule C, rule F, W3 specialization by key, H16 stage 2 rule 1b (spine specialization), budgets 200 nodes per expansion, 300 per specialization, 32 copies per origin, a program floor of 20,000 | Still no K1 to K3: a builder is a function whose body (after lets) is a lifted closure or a builder call (`Known.hs:153`), so `map f (Iter s h step) = Iter s h (...)` is not one. **But rule 1b already resolves `case G of ...` on a static value inside Known** (`Known.hs:377`): K2 has a precedent and can share its substitution code. |
| **Inline's quiet set** (`Inline.tQuiet`: no `Debug` kernel and no unknown call, transitively, a greatest fixpoint **[src: Inline.hs:85, 142]**) | The transitive Debug check that the rewrite rules need exists; ITER-e uses it, no new analysis. |
| **SPEC-64** (`Spec.Growth`: only instances on a growing chain count, 64 per definition **[src: notes/SPEC-64.md]**) | Every pipeline has its own state type, so `foldl`, `map` and the collectors get one type instance per pipeline. A recursion that wraps an `Iter` at each level (`go n it = go (n-1) (map f it)`) is a growing chain and stops at 64 with the SPEC message: correct, and listed as "does not fuse". |
| **CLOSURE-N** (closures of any arity, chunks of 9 **[src: CGen/ClosureChain.hs]**) | The unfused path no longer has an arity limit: a `zip3` step with many captures, or `Stream` built from such a step, compiles. Fused code is unaffected (direct calls of specialized clones). |
| **LAZY-1** (`overlay/Lazy.elm`, memoized `makeLazy`/`lazyValue` kernels, `runtime/fmn_lazy.h` **[src]**) | `Lazy` exists, so the bridge (ITER-f) no longer waits for it. The separation of 28 Nov holds: `Lazy` is computed once and shared, `Iter` is a recipe re-run per traversal. |
| **HOIST-1, HOIST-1b** (copy at entry for self tail loops owning a vector; fresh vectors unique; `firstIterOk` **[src: notes/HOIST-1.md]**) | Fused vector loops can lose the per-update test. Section 4 says which shapes meet the rule. |
| **Vector overlay**: `withCapacity`, `push`, `unsafeGet`, `unsafeSet`; `map`/`initialize` push into `withCapacity n` **[src: overlay/Vector.elm:199-236]** | The 28 Nov assumption "Vector has an initialise-then-set path" is true. `Vector.map` allocates a new vector; nothing maps in place yet. |
| **T5-A6 survey** (T4 rows) and rev 557 | The parser loops (`oneOf`, `chompExprEnd`, `chompListEnd`, `chompLetDefs`, `chompCaseEnd`, `chompIfEnd`, `chompDecls`, `chompVariants`, `Type.expression`) and `Type.Solve:solve` need a `loop` with `Step` **[src: T5-A6-SURVEY rows 43-56]**. Section 2. |
| Unbox slot cap still 8 words **[src: Unbox.hs:240]**; Inline size limit still 80 **[src: Inline.hs:94]**; no parameter split (rule 3) in Unbox **[src: grep]** | K3 still needed; a state record that holds a `Vector` still costs a dup/drop per step unless the vector moves to the accumulator (section 4). |

## 2. The `Step` module and T4

One module, `Step`, written once in ITER-a (decided Q8), used by three clients:

```elm
module Step exposing (Step(..), Next(..), loop)
type Step state a = Loop state | Done a      -- T4, elm/parser's names
type Next a s = Yield a s | Skip s | Stop     -- Iter
loop : state -> (state -> Step state a) -> a
```

* **T4 (translated compiler):** the parser kernel's `loop` combinator for the nine T5-A6 sites returns `Step`; `Solve:solve`'s work list
  is a `Step.loop`. Rev 557: these loops are rewritten in Haskell first and carried over by the translation rules, so the Haskell side
  uses a Haskell `Step` with the same constructor names and the rule maps one to the other. One type for T4 and T5 means the translated
  code and hand-written Firmiana read the same.
* **Iter:** early exit consumers use `Step` for their result: `Iter.foldlWhile : (a -> b -> Step b b) -> b -> Iter s a -> b`, `Iter.find`.
* **User code:** `Step.loop` is the general tail loop. It is self tail recursive with a known function argument, so W3 already
  specializes it into a C loop **[src: H16 1.4]**: no new pass.

elm/parser's `Parser.Step` stays a separate type (Elm compatibility).

## 3. Fusion (K1 to K3) against today's Known

Example: `Iter.range 1 n |> Iter.map f |> Iter.foldl g z`, `foldl` calling a recursive worker `go step g acc s`.

* **K1, constructor builders.** Extend `builders` (`Known.hs:153`): a body whose tail, after lets, is a constructor or record literal with
  at least one lifted closure in a field counts as a builder. W2's expansion then copies `map`, `filter`,
  `range`, `Vector.toIter` at the call site with known arguments substituted. Rule F must not float such a literal to a global when a
  field captures locals (invariant S); the scope checker (`FIRMIANA_KNOWN_CHECK=1`) is the test.
* **K2, case of a known constructor inside Known.** `foldl (Iter s h stepK) = case it of Iter a b c -> go c g z a` binds `c` to the
  known `stepK` before `go` is keyed, so W3 keys `go` on `(stepK, g)` instead of `Dyn`. Rule 1b's branch selection with
  substitution (`Known.hs:377-430`) is the model; K2 generalizes "static spine" to "literal produced by K1 in this body".
* **K3, inline a copy called once.** The specialized step has one call site (the loop); inlining it there lets Inline's case of known
  constructor remove `Next`. Needed because `Next Item St` of `hamnthstream` is about 10 words, over the 8-word cap, and the step is over
  80 nodes. Rule: a Known copy with exactly one call site is inlined regardless of size (no growth).

After K1 to K3 the loop carries `s` (a struct by value), `acc` and the captures; per element no allocation besides the user functions'
**[assumed; the ITER-b counters show it]**.

**Does not fuse** (correct, at closure speed): an `Iter` stored in data, a list of iterators, or passed through an unknown function or
port (and `Stream`); `concatMap` (the inner iterator sits in the state); self-referential sequences (`Lazy`'s job); pipelines over the
budgets (H22a's pragma and diagnostic); a growing chain (SPEC-64, section 1); an `Iter` consumed twice re-runs its producer; JS.

**Rewrite table** (later slice ITER-e, decided F2): `List.foldl g z (List.map f xs)`, `List.sum (List.filter p (List.range a b))` and the
like become `Iter` chains when the intermediate list is a direct argument and `f`, `g`, `p` are in `tQuiet`.

## 4. Vector loops and the HOIST rule

HOIST-1 removes the uniqueness test of each update in a self tail recursive function that owns a vector parameter and passes it to its
own tail call; HOIST-1b copies at entry only when each path through the first iteration updates the vector or is chosen by tests on
counters or `Vector.length` (otherwise the per-update test stays). A fused iterator loop meets this as follows.

**Collect into a new vector** (`Vector.fromIter`): written like `Vector.map`, a worker `go s acc` with `acc = withCapacity n` on `Just n`
(else `empty`) and `push`. `acc` is fresh, so HOIST's elision i makes every push untested, no copy at entry. Condition: after K3 the worker
must be one self tail recursive clone with `acc` an owned parameter. A `filter` (Skip path) is fine here: the Skip path does not touch
`acc`, and freshness, not `firstIterOk`, is what makes it unique.

**Update an existing vector** (`Iter.foldl (\i v -> Vector.update i h v) vec (Iter.range 0 k)`): after K1 to K3 the worker owns `v`
(the accumulator) and passes it to its tail call; `g`'s update is two calls deep, which HOIST's unique clones (`ucAssumed`) cover.
Accepted when the loop's continue/exit tests read only the range state (counters, `length`): copy at entry once, no tests after.
Refused (per-update test kept, still correct) when a `filter`/`takeWhile` on the vector's own elements decides the path (HOIST-1b,
R9Early's shape).

**In place map** (ITER-c): `Vector.fromIter (Iter.map f (Vector.toIter v))` with `f : a -> a` is rewritten to an index loop that
`unsafeSet`s into `v` itself. Every path through the first iteration updates (the index test is a counter test), so HOIST copies a
shared `v` once at entry and the unique case runs in place. Only length-preserving chains (`map`, `indexedMap`, `zip` with a second
source) qualify; `filter` keeps the fresh-vector collector.

**Three rules for the library and K3 so that the HOIST search sees the shape:**
1. The vector is an accumulator parameter, never a field of the iterator state `s` (a vector in `s` is a structure field in an owned
   position of a parameter that is not the vector itself, so it is not a family member, and without a parameter split it costs a
   dup/drop per step).
2. The step must not capture the vector (HOIST refuses captured vectors, R2); a step that reads it takes it as an argument, borrowed.
3. No `Debug.*` on the vector inside the loop (R3); this already matches the rewrite-table condition.

## 5. Ranges, collectors, `Lazy`, JS (unchanged decisions, short)

* `Iter.range lo hi` (inclusive) and `Iter.rangeBy lo hi step`, `where a has add, compare, fromInt`; the state is a remaining count plus
  the current value, so `range 0 255 : Word8` ends instead of wrapping. Float: element `i` is `lo + toFloat i * step`.
* `List/Array/Vector/Set/Dict.toIter` and `fromIter` as module functions in ITER-a; as attached members (`builtinHas`, A5 rule 2,
  result-type selection like `zero`) in ITER-d. `BContainer` needs a per-type split; Set/Dict use A4b's gated comparable containers.
* `Lazy` bridge: `LList a = Nil | Cons a (Lazy (LList a))`, `LList.toIter`, `LList.fromIter`.
* JS: plain Elm output, correct and unfused; generic `has fromIter` waits for JS-FEATURES option A.

## 6. Range sugar for `.fmn`

**Elm grammar check [src: Parse/Symbol.hs:33-66, Parse/Number.hs:142-160; elm/* `infix` lists; run: elm0193, ITER-a]:** the operator lexer
accepts any run of symbol characters, but between two terms `a .. b` never reaches it: the argument parser takes the first `.` as a record
accessor and fails (EXPECTING RECORD ACCESSOR; `1..n`: WEIRD NUMBER). Only `(..)` lexes as an operator (UNKNOWN OPERATOR). No elm/*
package declares `infix ..` (the declared set is `&& * + ++ - / // /= :: < </> << <= <?> <| == > >= >> ^ |. |= |> ||`),
and since 0.19 no other package may. `1..5` fails earlier, in the number lexer (`NumberDot`). `..` appears elsewhere only in
`exposing (..)` and `T(..)`, parsed separately. **Every expression containing `..` is therefore an error in Elm**, so any meaning given
to it in `.fmn` changes no valid Elm program. `.elm` files keep Elm's error (elm-strict mode).

| option | example | for | against |
|---|---|---|---|
| R0. functions only | `Iter.range 1 n` | nothing new to parse; works in `.elm` | longer; Roc/Rust/Haskell users expect a range form |
| **R1. `..` as a non-associative operator, precedence 4 (with comparisons)** | `1 .. n \|> Iter.map f \|> Iter.sum` | short; binds tighter than `\|>`, looser than `+` (`0 .. n - 1` means `0 .. (n - 1)`); an ordinary `Iter`, fuses | needs a desugar (`..` is not definable by users) |
| R2. list brackets | `[1 .. n]` | Haskell look | suggests a `List`; either allocates (then it is `List.range`) or is an `Iter` dressed as a list: confusing in both cases |
| R3. R1 plus step and exclusive forms | `a ..< b`, `[a, a+s .. b]` | complete | more syntax; `rangeBy` covers it |

**Recommendation R1:** `a .. b` in `.fmn` desugars in the parser to the canonical `Iter.range a b` (resolved without an import of `Iter`,
like `::`), inclusive like `List.range`; step and exclusive ranges stay functions (`Iter.rangeBy`, `Iter.until`). Also teach the `.fmn`
number lexer that digits followed by `..` end the number, so `1..n` works without spaces (in `.elm` it stays `NumberDot`). Error texts:
in `.elm`, Elm's own report with the existing elm-strict hint to rename the file to `.fmn` (the source parses as Ficcus); `[a .. b]`
in `.fmn` is RANGE IN A LIST.

**RANGE-2 (12 Dec, decided): the step form.** `a .. step .. b` is `Iter.rangeBy a b step`; the step is the difference (as in F#), not the
second element (as in Haskell). Section 7.8.

## 7. Tests and benchmarks

**Tests** (`firmiana-tests/iter/`): goldens from Elm 0.19.3 with the same `Iter`/`Step` modules (`vecshim` for Vector; `..` cases compared
with their `Iter.range` spelling). Groups: adapters and edges (empty range, `range 0 255 : Word8`, Float digits, `take 0`); Set/Dict order
against `toList`; `fromIter` by result type, the ambiguity text, a user member; must not fuse (`Debug.log` in `f`, `concatMap`, a growing
chain); must fuse: no allocation per element by the runtime counters and no `fmn_ap` in the loop's C; HOIST shapes of section 4 with
`vec_copy` counts. `rcfuzz.py` gets an `iter_shape`. The 16 suite programs stay byte identical.

**Benchmarks** (`results/iter/`, `firmiana-tools/iter_bench.py` for `hamnthstream`, median of 5, idle machine, answers equal):

| program | compared with | gate |
|---|---|---|
| **`hamnthstream` (d), `HamNthIter.fmn`**: the same `St` and `step` as (b), as `Iter.unfold` + `Iter.nth` | (a) direct loop: 12.3 ms at 10^6, 652 ms at 10^8 **[run, 8 Dec, below]**; 6,960 ms at 10^9 **[run, 17 Nov, not re-run]** | **(d) <= 1.2 x (a)**, 10^9 in the night queue |
| range, map, filter, sum at 10^8 | hand written loop | <= 1.2 x |
| `Vector.toIter`, `map`, `Vector.fromIter` at 10^7 | `Vector.map` | <= 1.2 x; in place after ITER-c: faster than `Vector.map` |
| vector update over a range (section 4) | the same loop written by hand (HOIST applied) | <= 1.2 x, `vec_copy` equal |
| `Dict.toIter` then `foldl`, 10^6 keys | `Dict.foldl` | <= 1.5 x |
| (b), (c) | before | unchanged (`Stream`/CIS) |

**`hamnthstream` baselines, 8 Dec (ITER-a, bin/elmficITERA1, no fusion).** `--rc`, gcc 16.2.1 `-O2 -ffp-contract=off`, wall time of the
whole program, **median of 7**, one run at a time under a 4 GB cap, **not an idle machine**: `nice -n 10` and `taskset -c 2,3` (two
physical cores), load average 2 to 5 from other work. Answers equal in all four. Command:
`nice -n 10 taskset -c 2,3 python3 firmiana-tools/iter_bench.py --elm bin/elmficITERA1 --elm-home H --out DIR --runs 7`.

| variant | 10^6: ms (min .. max) | x (a) | peak MB | 10^8: ms (min .. max) | x (a) | peak MB |
|---|---|---|---|---|---|---|
| (a) direct loop, `HamNth.fmn` | 12.3 (11.8 .. 15.0) | 1.00 | 9.3 | 652 (641 .. 666) | 1.00 | 29.4 |
| (b) CIS stream, `HamNthStream.fmn` | 41.3 (40.5 .. 43.9) | 3.36 | 11.6 | 3,413 (3,396 .. 3,491) | 5.24 | 38.7 |
| (c) CIS, list queues, `HamNthStreamList.fmn` | 177 (170 .. 195) | 14.4 | 6.1 | 78,309 (74,772 .. 79,355) | 120 | 83.4 |
| (d) unfused `Iter`, `HamNthIter.fmn` | 33.9 (33.6 .. 35.6) | **2.75** | 11.6 | 2,978 (2,898 .. 3,305) | **4.57** | 38.7 |

ITER-b's gate, (d) <= 1.2 x (a), is therefore about 14.8 ms at 10^6 and 782 ms at 10^8; unfused (d) is already a little faster than (b).

### 7.1 Measured today: four ways to sum (8 Dec, bin/elmficHead, no compiler change)

Programs in the session scratchpad (`Main.fmn` with `Cli.arguments` choosing the mode; `hand.c`). gcc 16.2 `-O2 -ffp-contract=off`,
median of 5, `Clock.monotonic` around the fold only, under the 4G memory cap; allocations per element = `FMN_STATS` allocs of the mode
minus those of a mode that only builds the data, at 10^6. Answers equal in every run. `GLIBC_TUNABLES=glibc.malloc.hugetlb=1` for all
rows: without it the Firmiana vector (built by `push` into `withCapacity`) got no transparent huge pages here (THP = madvise) and the
known fold took 0.94 ns, although its loop is the same five instructions as the hand-written one (checked in the disassembly).

| way | Vector Int, 10^8: ns/elem | allocs/elem | List Int, 10^7: ns/elem | allocs/elem |
|---|---|---|---|---|
| (1) hand-written C | 0.23 (not vectorized at `-O2`: GCC's very-cheap cost model; `-O3` vectorizes, 0.20) | 0 | 0.98 | 0 |
| (2) `foldl (+)`, known function | 0.24 (W3 loop, `+` inlined) | 0 | 3.57 (`fmn_o_ip` cells, Int inline; gap is memory layout, not analyzed) | 0 |
| (3) `foldl f`, `f` chosen at run time | 1.35 (`fmn_ap2` per element) | 0 | 4.05 | 0 |
| (4) `{sum, count}` accumulator, unknown `f` | 4.56 | **1** (the record is boxed to pass through `fmn_ap2`) | 7.31 | **1** |

**What ITER fusion recovers in (3), and what not.** K1 to K3 specialize on *known* functions; they remove the iterator's own costs
(the `Next` value, the step closure, the state) but leave a call of an unknown `f` as `fmn_ap2`: (3) stays at about 1.1 ns above (2) per
element, with no inlining and no vectorization. Not recoverable by any pass: an `f` that really comes from data, a port, or a parameter
of a function the specializer is refused (budgets, H22a). Recoverable by a rule outside ITER (proposal **K4, known alternatives**): when
the unknown function is an `if`/`case` over a few known closures, as here, unswitch the loop (`foldl (if c then f else g)` becomes
`if c then foldl f else foldl g`), each branch then (2), under the per-origin budget. (4) needs neither: its fix is the closure ABI
(a record accumulator passed unboxed, or the boxed cell reused: `reuse_hit` is 0 today). With a known function (`hamnthstream`'s case)
the record stays a C struct, 0 allocations.

### 7.2 ITER-a as built (feat/iter-a, bin/elmficITERA1)

`overlay/Step.elm`, `overlay/Iter.fmn` (C and JavaScript builds, `.fmn` importers only); `Parse.RangeSugar`, `Parse.RangeImport`,
`Canonicalize.RangeSugar`, `Firmiana.IterOverlay`; tests `firmiana-tests/iter` (gate step `iter`). `..` is read only by `.fmn` parses; a module
that uses it gets `import Iter as FmnRange`, so other programs build as before. No fusion.

Departures from the note above:
* Conversions are `Iter.fromList`/`toList`, `fromArray`/`toArray`, `fromSet`/`toSet`, `fromDict`/`toDict`, `fromVector`/`toVector`, not
  `List.toIter`/`fromIter` and so on: elm/core's modules cannot gain values from the overlay. Q2's `1 .. n |> List.fromIter` is
  `Iter.toList (1 .. n)` until ITER-d.
* `Iter.range`, `rangeBy`, `until` have size hint `Nothing` for every type: `add`, `compare`, `fromInt` give no way from `a` to an `Int`
  count. ITER-c's preallocation for ranges needs a decision (a member to `Int`, or a rewrite). **Decided and built in ITER-c (8 Dec):
  a rewrite**, below.
* A range's state is `( Int, a, Bool )` (index, current element, more), not a remaining count; element `i` is `lo + fromInt i * step`,
  and a step that does not move the element (wrap, large `Float`) ends the range. **ITER-c:** this stays the generic form (`Float`,
  `Float32`, `rangeBy` at every type, the JavaScript build).

**ITER-c range decision (feat/iter-c, bin/elmficITERC1).** In the C build, `Iter.range` and `Iter.until` at `Int` (`Int64`) and at the
sized integer types are `Iter.rangeCounted` and `Iter.untilCounted` of the overlay (same types; `Firmiana.Mono.Spec.IterRange`, called from
`Spec.Resolve` when the element type at the use is exact). Their state is ( remaining, element, whole ): the length is exact,
`fmnToBits hi - fmnToBits lo + 1` in wrapping `Int` arithmetic (`fmnToBits` is `identity` at `Int` and the type's `toInt` kernel at a sized
type, the bit pattern for `Word64`), the element steps by `add x (fromInt 1)` and is not compared, and `whole` is read only when the
count reaches 0. Fused, this is a counted loop: no `fromInt` of an index, no moved check, no `more` flag per element. The size hint is
`Just n`, so `Iter.toVector` allocates once (`withCapacity`); other sources keep `Nothing` and grow as before. Edges: a range of more
than `maxInt` elements (only `Int` and `Word64`) counts down through the negative numbers and has hint `Nothing`; the whole 64 bit domain
(2^64 elements, `minInt .. maxInt`, `0 .. Word64.maxValue`) starts at count 0 with `whole`, so all 2^64 elements come. `rangeBy` stays
generic (an `Int` step count needs a division that `Word64` cannot do in signed `Int`; RANGE-2, section 7.8: counted too, with that
division written out). Tests: `firmiana-tests/iterfuse` RangeEdges
(the 8 bit domains, the tops of `Int` and `Word64`, the whole domains taken from, above `maxInt`, empty, single, `until`; literal
goldens) and FuseCollect (allocations of `toVector` the same at two sizes).
* `Set` and `Dict` iterators walk `toList` (the tree constructors are not visible to the overlay): no lazy tree walk, and the 1.5x
  `Dict.toIter` gate of section 7 is not expected to hold yet.
* `Stream`, `toStream` and `fromStream` are in `Iter` (no `Stream` module). Added: `indexedMap`, `find`, `length`, `sum`, `until`.
* `nth` counts from 0. With a project or package module `Vector`, `Iter` has no `fromVector`/`toVector`; with one named `Iter`, `..` is
  an unknown operator.
* JavaScript: `Int64` is a JavaScript number there (before ITER-a too), so `Int64` ranges near the limits are inexact on that target.

### 7.3 ITER-b as built (feat/iter-b, bin/elmficITERB1)

New modules `Firmiana.Mono.KnownIter` (pure helpers), `Firmiana.Mono.IterState` (a pass between Inline and Unbox); hooks in `Known`
(`iterOn`: `FIRMIANA_NO_ITERFUSE` unset, expansion on, the program has `Iter` clones) and `Unbox`. Switches: `FIRMIANA_NO_ITERFUSE=1` (all of
ITER-b off), `FIRMIANA_ITERFUSE_NO_K3=1` (test only). Counters in `FIRMIANA_KNOWN_STATS`: `iter-expansions`, `iter-expand:<name>`,
`iter-value-copies`, `iter-case-reductions`, `iter-inlined-once`, `iter-tuple-reductions`, `iter-state-args/params/results`, refusals
`iter-refused-*`, `iter-case-refused-*`, `iter-inline-refused-*`. Tests `firmiana-tests/iterfuse` (step `iterfuse`) and
`firmiana-tests/iterb_identity.py` (step `iterbid`); `firmiana-tools/iter_chain_bench.py`.

* **K1.** Builders are the `Iter` module's functions whose tail is the `Iter` constructor (grown by saturated tail calls of builders).
  At an `Iter` parameter position (a parameter only scrutinized by an `Iter` pattern or passed on at such a position) a builder call is
  expanded without W2's known-argument condition, also through lets and at the tail of the result. A top-level value whose body is an
  `Iter` (`fibs = Iter.unfold ...`) is copied at the use.
* **K2.** `case Iter a b c of Iter s h k -> body` is reduced in Known; lifted copies that capture the pattern variables are rewritten
  with the substitution.
* **K3.** After the rounds, a copy (or a non-recursive input function, not main, without lambdas) with one live reference, called from
  an `Iter` copy, is inlined there regardless of size; then `case (.., (e1, .., en)) of (x1, .., xn)` is let-bound.
* **Added (not in section 3).** `IterState` makes a reference state, accumulator or result parameter of an `Iter` copy a struct when all
  calls pass that struct: without it `St` and tuple/record accumulators were boxed per element. `Unbox`: a reference pattern variable
  bound to a struct field becomes that struct (its uses are arguments; the generator boxes them) and constructor arguments are flattened
  at the layout's field classes; before, the variable was bound to the struct's first leaf (latent, RcCheck "read when not alive").
  `overlay/Iter.fmn`: `range`/`rangeBy` steps have one `Yield` leaf (Inline's rule A does not copy a non-tiny branch twice).
* **Departures.** `Debug.log` in `f` fuses (the pull order is Elm's; NoFuse checks the output only). `take`, `indexedMap`, `zip` fuse
  but allocate per element (a struct in a struct is boxed). The "146 compiles" set was not found; `iterb_identity.py` compares 228
  (114 programs, --rc and --no-rc): identical to elmficITERA1.

* **Measured (8 Dec, elmficITERB1, `nice -n 10 taskset -c 2,3`, median of 7, answers equal).** hamnthstream (d) / (a): 10^6
  14.8 / 12.5 ms = **1.18** (load 2.6); 10^8 742 / 809 ms = **0.92** (load 9 falling to 3); (d) allocates nothing per element.
  Chain `range 1 n |> map (*3) |> filter |> sum` at 10^8: 108 ms against the hand loop's 49 ms = **2.21, gate missed** (unfused
  1,121 ms, so fusion is 10x). The fused loop has no closure or allocation; the gap is the generic range step per element
  (`fromInt` of the index, the "element moved" compare, the `more` flag), not vectorization (both loops the same without it). The
  fix is in the range itself: with ITER-c's range decision (section 7.2) an `Int` range can step the element directly.

### 7.4 ITER-c as built (feat/iter-c, bin/elmficITERC1)

* **Counted ranges and preallocation:** section 7.2, "ITER-c range decision".
* **In place map (section 4).** `Canonicalize.IterInPlace` writes `Iter.toVector (Iter.map f (Iter.fromVector v))` (calls, `|>`, `<|`)
  as `Iter.fmnMapVector f v` (that chain, in the overlay). At `f : a -> a` with exact types the resolver sends it to
  `fmnMapVectorInPlace`, a loop of `Vector.update i f` ending on a counter: HOIST tests the vector once at entry (copies a shared one
  there), the updates are in place. The redirect matches the use with the target's own scheme (`Spec.Resolve.viaCloneOwn`). Inside a
  function polymorphic in the element type (class keyed) the chain stays the fresh-vector collector. JavaScript: the generic chain.
* **HOIST conditions:** `firmiana-tests/iterhoist` (gate step `iterhoist`, hoist1's runner with `--cases`, EXPECT names may be
  `Module.function`): collect into a new vector `fresh`, update over a range and the in place map `hoisted` with `vec_copy` equal to
  `FIRMIANA_NO_HOIST=1`, a loop decided by the vector's elements refused. Gate step `hoist1` (17 cases) added to gates.sh.
* **Measured (8 Dec, elmficITERC1, `nice -n 10 taskset -c 2,3`, median of 7, answers equal).** Chain at 10^8: 50.3 against 50.5 ms
  = **1.00** (10^6: 1.10; load 5). hamnthstream (d)/(a) at 10^6: 16.5 / 14.4 ms = **1.15** (load 5). Vector at 10^7, 10 rounds:
  toIter/map/fromIter 151 ms against `Vector.map` 466 ms = **0.32** (in place); update over a range 128 against 134 ms = **0.96**,
  `vec_copy` 0 = 0 (load 4.5). gourdon (CountPrimes, M, T) C identical to elmficITERB1; programs without Iter 228/228 identical.
* **Departures.** `rangeBy` stays generic. The test runner accepts one gcc warning, `-Wfree-nonheap-object` on a static nullary object
  (`fmn_nul<k>`, immortal) in an unfused `take` loop (RangeEdges); it was seen in ITER-b too.

### 7.5 ITER-d as built (feat/iter-d, bin/elmficITERD1)

New modules `AST.IterMembers` (containers, member types), `Canonicalize.IterMembers` (the names), `Reporting.Error.Iter` (texts).
Tests: `firmiana-tests/iter` Members, Selectors and three rejects (66 checks). `Known`, `KnownIter` and `Canonicalize.IterInPlace` are
unchanged.

* **Where the names exist:** only in a module that has the core `Iter` (an `import Iter`, or `..`). Without it, `List.toIter` is Elm's
  NAMING ERROR.
* **Qualified** `List/Array/Vector/Set/Dict.toIter` and `.fromIter` (also through an import alias) are the `Iter` conversion itself
  (`Vector.fromIter` is `Iter.toVector`), so fusion and the in place map see the same call. C and JavaScript.
* **Bare** `toIter : a -> Iter s b` and `fromIter : Iter s b -> a` are selectors of that fixed type; `fromIter` is picked by the result.
  A custom type with the members (G70) is picked the same way. A value of a type that nothing settles is AMBIGUOUS TYPE (no default);
  a function infers `where a has fromIter`.
* **`builtinHas`:** `BIterable` (Array, Vector, Dict, Set) is split from `BContainer` (records, `Maybe`, `Result`); it and `BList` have
  `toIter` and `fromIter`. `Set.fromIter` and `Dict.fromIter` need `comparable`. `toIter` and `fromIter` (unlike the containers' `compare`) need no type with a `where` block in sight.
* **Fixed (A5a):** a constraint variable that is only in the `where` lines (`s` in `c has toIter : c -> Iter s Int`) got the type of the
  first call for every call of the same definition in one body ("the member has another shape than the constraint"; also with two
  custom types and no `Iter`, on elmficITERC1). `Spec.Inference.deadByMembers` now binds only variables of the use's own type.
* **Not done:** JavaScript refuses the bare names and `where` lines over them (NOT AVAILABLE IN JAVASCRIPT YET; for the `where`
  functions its text asks for a bug report, which is wrong here; ITER-de: now a normal error, "its `where` lines need `toIter` or `fromIter`, which JavaScript does not attach yet"). The bare `fromIter`/`toIter` do not take part in the in place map
  rewrite (it matches the written conversions).

### 7.6 ITER-e as built (feat/iter-e, bin/elmficITERE1)

* **Where.** `Firmiana.Mono.ListFuse`, on the specializer's output before Known, counted builds only (the `--no-rc` oracle text does not
  change; JavaScript never sees Mono, so `.elm` JS is unchanged by construction). `FIRMIANA_NO_LISTFUSE=1` off, `FIRMIANA_LISTFUSE_STATS=1`
  prints the number of chains rewritten. A program where nothing is rewritten is returned as it was.
* **The table.** Consumer `List.foldl g z`, `List.sum`, `List.product`, `List.length` (the last three recognised as core writes them,
  `foldl g0 z0` of their parameter); stages `List.map f`, `List.filter p`, any number, nested as direct arguments (Spec has already
  resolved `|>`/`<|`); source `List.range a b` or any other list. Fires when it removes a list (a stage, or a range source). The chain
  becomes a call of a new self tail recursive clone `listFuseLoop g z f1 .. fn xs` (or `.. a b`): its arguments are the chain's own,
  in Elm's order of evaluation, so `Debug.log` in `z` or `xs` keeps its place; a partial application (`let _pa = v in clone`) and any
  value that is not a variable/literal/function is bound before the call in that order, so Known sees the functions and specializes the
  loop to direct calls (no `fmn_ap`, no allocation per element for a range source).
* **The Debug condition: not `tQuiet` alone.** Elm runs `map`/`filter` from the right end (`foldr`) before the consumer; the loop runs each
  element through all stages. Every function the loop calls must be *calm*: in `Inline.quietClones` (= `tQuiet`, now exported) and,
  narrower, no crash and no escape: kernels only the first order ones of `Basics`, `Bitwise`, `Char`, `String`, `List`, `Tuple`, `Sized`
  (not `String.map/filter/any/all/foldl/foldr`, `List.map2..5/sortBy/sortWith`, nor `Vector`, `Lazy`, `JsArray`, ...), `==`/`/=` only at
  types without functions (Elm's crash 5; deep through `mpUnions`), every function clone named in the body calm, no call of a top level
  value. **Finding (for Inline's owner):** `tQuiet` itself counts as quiet a body that passes a printing function to a higher order
  kernel (`String.map (\c -> Debug.log ..) s`) or calls a function-typed top level value (`pick = if c then loud else identity`); ITER-e
  closes both for its own use and does not change Inline. `modBy 0` is 0 in Firmiana (decision L1), so arithmetic is calm.
* **Tests.** `firmiana-tests/listfuse` (gate step `listfuse`, 33): FuseList 19 chains (captures, partial applications, kernels and
  constructors as functions, records, tuples and strings, Float, empty and negative ranges, Debug.log in `z` and `xs`), FuseRange 5
  (allocations equal at size 1000 and 2000), NoFuse 0 (Debug.log in f, g, p, through a call, through `String.map`, a function-typed
  value, an unknown function: Elm's line order, map from the right), CrashTodo and CrashEq (the crash Elm reaches first: `f at 5`, not
  `f at 3`); Elm 0.19.3 goldens; --rc gcc/clang/ASan+UBSan/DROP_ALL and FIRMIANA_NO_LISTFUSE=1. `firmiana-tests/itere_identity.py` (step
  `itereid`): the iterbid programs against elmficITERC1, identical where nothing is rewritten, identical with the switch where something
  is (clo 5 chains, lists 2, acc 2, dict, letnum, rand, E2Random, E2Seed 1). `iterbid` now runs with FIRMIANA_NO_LISTFUSE=1.
* **Measured (8 Dec, `firmiana-tools/list_chain_bench.py`, `nice -n 10 taskset -c 2,3`, median of 7, load 8, answers equal), 10^7.**
  `List.range 1 n |> List.map |> List.filter |> List.sum`: fused 0.52 ns/elem, hand C 0.57, table off 64.2 (**0.91x hand**, 123x faster
  than today). `List.foldl (+) 0 (List.map f data)` over a built list: fused 1.05, hand 1.06, off 34.3 (**0.99x hand**). The plain
  `List.foldl (+) 0 data` (no rule) measured 1.04 against hand 1.13 here, not section 7.1's 3.6x: this list is built in order by
  `List.range` into consecutive cells (and the hand list by `malloc` in order); 7.1's layout gap was not analyzed and is not reproduced.
* **Departures.** The table writes List loops, not `Iter` chains: the `Iter` module is in a build only when the program imports it
  (never in a `.elm` program), and the loop needs nothing from it. `foldr`, `filterMap`, `indexedMap`, `concatMap`, `any`/`all` and
  chains ending in a list (`map f (map g xs)`) are not in the table. A function that itself uses a List HOF (`\n -> List.sum (..)`) is
  not calm (the HOF calls an unknown function), so its chain stays.

### 7.7 ITER-fix: a pattern variable that only a closure uses (fix/iter-step, bin/elmficITERFIX1)

* **Finding (ITER-f).** A consumer that takes an `Iter` apart, calls its step outside a thunk and keeps the next state in a closure
  (`Yield a next -> Cons a (\() -> help step next)`) over a fused `range` or `take` gave C that did not compile (`f1_init` too few
  arguments) or an RcCheck error, `--rc` only. **Cause: not K1-K3 but Unbox (W7a rule 2).** The fused step is an unboxed worker; at
  `case step s of ..` Unbox binds a pattern variable from the slots only when it `occurs` in the alternative, and a lifted closure takes
  its captured values by name (`MGlobal` of the lifted clone), so `next` was never bound and the free name became a parameter of the
  enclosing functions. ITER-b's state unboxing adds a second fault: the layout holds `next` as a struct while the closure captures a
  reference. **Not Iter only:** any case on the call of an unboxed Known worker whose alternative uses a pattern variable only in a
  closure (a recursive `pick g n` returning `A Int Int`, `case pick f n of A v w -> .. \() -> v ..`) failed the same way.
* **Fix** (`Firmiana.Mono.UnboxCapture`, hooks in Unbox): a variable captured by a clone that the alternative refers to is used (bound from
  its slots); a struct field that some site binds to a reference variable captured by a closure, directly or through an alias
  (`let _pa = next`, the arguments of a lifted partial application `inside step next`), is a reference in the family's layout (the
  constructor leaf boxes the struct, one box per element for that consumer only). Programs without such a site: C unchanged (iterbid 228/228 with and without the List table, iter/iterfuse programs
  26/26, against elmficITERDE1).
* **Tests.** iterfuse CaptureStep (range, empty range, `take`, `filter`, `map`, the element in a closure, the step inside the thunk) and
  CaptureWorker (Int, tuple and list fields), also `--no-rc`; both fail on elmficITERDE1.

### 7.8 RANGE-2 as built: `a .. step .. b`, counted `rangeBy` (feat/range2, bin/elmficRANGE2)

* **Syntax.** Inside one operator chain `..` next to `..` groups to the left (`Canonicalize.RangeSugar.joins`); the rewrite turns two parts
  into `range`, three into `rangeBy`, more into TOO MANY PARTS IN A RANGE (`Reporting.Error.Range`). Same precedence as `a .. b`; next to a
  comparison it stays INFIX PROBLEM; `[a .. s .. b]` is RANGE IN A LIST; `.elm` files are unchanged. A negative step needs a space before
  it: `..-` is one operator to the lexer (as with a negative end before). The arguments are evaluated in the order of the call
  (first, last, step), which only `Debug.log` can show.
* **Count.** In the C and WASM builds `rangeBy` at `Int` and the sized integers is `rangeByCounted` of the overlay (`Spec.IterRange`): the
  state of `rangeCounted`, the number of elements `distance / |step| + 1` in unsigned 64 bit arithmetic (`fmnUnsignedDiv`, written in
  signed `Int`), then only `add x step`. The new functions stand at the end of the overlay, so the C of other programs keeps its positions. Only a step of 1 or -1 over a whole 64 bit domain has 2^64 elements (`whole`). Size hint `Just n`
  up to `maxInt`, so `Iter.toVector` allocates once. `Float`, `Float32` and JavaScript keep the generic form.
* **Speed.** 1 to 6 * 10^8 by 3 through map and filter, user cycles, GCC / Clang: generic 1.23 / 1.22 G, counted 0.41 / 0.75 G, the loop
  written by hand 0.59 / 0.85 G (12 Dec, load 5, best of 5).
* **Tests.** iter `Steps` and rejects; iterfuse `FuseStep` (must fuse), `StepEdges` (every step and start of the 8 bit types against a loop
  over `Int`; the ends of `Int` and `Word64`), `StepCounts` (`stepcounts.py`: 800 ranges of `Int` and `Word64` against Python). On
  JavaScript an `Int` is a double: the `Int end` lines of `StepEdges` are a known difference in `jsfeat.py`.
* **Bounds tests of `Vector.get` in such loops:** made once before the loop since RANGE-3 (docs/RANGE-CHECKS-DESIGN.md, "As built"; `Firmiana.Mono.RangeGuard`).

## 8. Slice plan

Order follows rev 556 (ITER slices from 14 Dec). Each slice: own worktree, `bin/elmficITER<x>`, gates.sh plus its targeted step, an nq
`iter<x>-affected` job.

| slice | content | size | model | targeted gates |
|---|---|---|---|---|
| **ITER-a** core | `Step` module (`Step`, `Next`, `loop`) with T4's names; `Iter` library (`range`, `rangeBy`, `unfold`, `map`, `filter`, `take`, `zip`, `concatMap`, `foldl`, `foldlWhile`, `nth`, `toStream`); `toIter`/`fromIter` module functions for List/Array/Vector/Set/Dict; ranges over sized types and Float; `..` operator and `1..n` lexing in `.fmn`; `HamNthIter.fmn` unfused baseline | 2 sessions | Sonnet | `firmiana-tests/iter` (Elm goldens, C and JS legs); elm-strict `..` refusal; suite byte identical; attach unchanged |
| **ITER-b** fusion | K1, K2, K3 in Known; counters in `FIRMIANA_KNOWN_STATS`; switch `FIRMIANA_NO_ITERFUSE=1` | 2.5 to 3.5 | Opus High | **hamnthstream (d) <= 1.2 x (a) at 10^6 and 10^8** (10^9 queued for the night); chain benchmark; `FIRMIANA_KNOWN_CHECK=1` and RcCheck on all iter cases; must-fuse and must-not-fuse groups; h16/stage2/known steps; suite and C of non-Iter programs byte identical |
| **ITER-c** vector collectors in place | `Vector.fromIter` preallocation; in place map rule (section 4); the three HOIST conditions checked by a test that reads the HOIST counters | 1 to 1.5 | Opus Medium | hoist1 step (17 cases, `vec_copy` equal); gourdon and sieve unchanged; Vector benchmarks above; `--san` |
| **ITER-d** attached members | `fromIter`/`toIter` in `builtinHas` with the `BContainer` split; ambiguity error text; user members via G70 | 1 to 1.5 | Sonnet | a5/a4b/attach steps; iter member cases; typetests unchanged |
| **ITER-e** List rewrite table | the fixed table, `tQuiet` as the Debug condition, direct-argument check | 1 to 1.5 | Opus Medium | Debug order cases against Elm; corpus (compat) unchanged; List chain benchmark reported |
| **ITER-f** bridges | `LList` over `Lazy`; `Stream` docs; WASM leg of the iter tests | 0.5 | Sonnet | lazy1 step; iter WASM leg |

Total 8 to 10.5 sessions (28 Nov: 9 to 12; `Lazy`, the Known infrastructure and the transitive Debug check now exist). T4's parser loop
sites are T5 work that imports `Step` after ITER-a merges; ITER-a must merge before A4d's package conversions fix `toIter`'s shape.

**Biggest risk:** still K2 (capture scope when a known closure sits in a constructor field). Fallback: consumers taking the step as a
direct argument (`Iter.foldlWith step g z s`), which W3 already specializes.

## 9. Questions for the user

1. **Range sugar:** `a .. b` as an inclusive `.fmn` operator desugaring to `Iter.range` (R1), with `1..n` lexed in `.fmn`; step and
   exclusive ranges as functions? *Recommend yes (R1).*
2. **`[a .. b]`:** leave it an error in `.fmn` too (it reads as a List)? *Recommend yes; `List.range` and `1 .. n |> List.fromIter`
   cover it.*
3. **In place map (ITER-c):** only for length-preserving chains with `f : a -> a`, `filter` always into a fresh vector? *Recommend yes.*
4. **T4 sharing:** the Haskell side gets a `Step` type with the same constructor names, mapped by the translation rule to `Step.Step`,
   rather than reusing elm/parser's `Parser.Step`? *Recommend yes (rev 557: debug once, in Haskell).*
5. **ITER-b model:** Opus High for fusion, the others Sonnet or Opus Medium as in the table? *Recommend yes.*
6. **K4 (known alternatives, section 7.1):** a separate small Known slice after ITER-b? *Recommend yes, measured on (3).*
7. **Re-baseline:** re-measure (a), (b), (c) of `hamnthstream` on today's compiler in ITER-a before the gate is applied? *Recommend yes;
   the 17 Nov numbers predate HOIST, CASE-sw and W7.*
