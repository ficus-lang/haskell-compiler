# PERF-borrow: why `Dict.get` consumes its dictionary, and a narrower rule

15 December 2026, branch `design/perf-borrow` from `fix/keyed1` b13460bf. Design only, no compiler change. **Slices 1 and 2 are
built: section 7** (16 December, branch `perf/borrow-path`).

**Result.** Borrow inference already exists and works. One rule in it is too wide. Narrowing it gives 2.5 % (test1) to 3.8 %
(dx0) on the self-hosted compiler and 10 to 51 % on programs that look up reference values. Recommended, as one small slice.

## 1. Today

`Firmiana.Mono.Borrow.inferBorrow` starts with every reference parameter borrowed and makes it owned, to a fixed point over all
clones (so mutual recursion is covered), when:

- it is used in an owned position: returned, stored, captured, bound by `let`, given to an owned parameter, an `o` letter of
  `Kernel.kernelSig`, or an unknown function (`ownedVars`);
- a self tail call gives it a value that dies in the loop (`tailBad`);
- the update, steal and hybrid rules below say so.

`Rc.Walk` then places the counts and `RcCheck` checks them. A closure consumes its arguments; its entry function drops those
that the function borrows: the owned wrapper, for partial applications too.

**The cause is the hybrid rule** (`hybridOwned`, S4b). A parameter is owned when it is matched against a recursive type, some
part of it is consumed *somewhere*, and some part goes to a recursive call *somewhere*. In `Dict.get` the `EQ` branch consumes
`value` (`Just value`) and the other branches recurse. No path does both, but the rule does not look at paths.

So it depends on the value type. `Dict k Int` already borrows; `Dict k (List Int)` owns, with 3 dups and 3 drops per shared
node. In the self-hosted compiler 30 of 67 copies of `Dict.get` and 18 of `Dict.member` own the dictionary.
`Dict.foldl` and `List.member` own only where an element goes to an unknown function; specialized copies borrow.

The rule cannot simply go: without it (`FIRMIANA_BORROW_S3=1`) wordfreq needs 12.6 % more instructions, because `Dict.insert`
no longer reuses its path.

## 2. Measured

`instructions:u`, generated C edited by a script. *get* = `Dict.get` and the functions that only pass the dictionary on (370 in
the compiler); *+folds* = also `List.foldl`, `List.any`, `Dict.foldl`, `Dict.foldr`.

| program | today | get | +folds |
|---|---:|---:|---:|
| compiler, test1 cold | 23.977 G | 23.374 G (-2.5 %) | 23.473 G (-2.1 %) |
| compiler, dx0 cold | 13.236 G | 12.737 G (-3.8 %) | 12.739 G (-3.8 %) |
| compiler, dx0 warm | 8.775 G | 8.435 G (-3.9 %) | 8.438 G (-3.8 %) |
| 2 M `Dict.get` (`member`: the same), `Dict Int (List Int)`, 100,000 keys | 1,122 M | 551 M (-51 %) | same |
| interpreter, `Dict String Value` | 163.9 M | 147.3 M (-10 %) | not run |
| wordfreq (`Dict String Int`) | 875 M | nothing to change | not run |
| 20 consuming `Dict.foldl`, shared dictionary | 406 M | same | 373 M (-8 %) |
| one consuming `Dict.foldl`, unique dictionary | 170 M | same | 174 M (+2 %) |

The totals include building the dictionary; a lookup alone falls from 479 to 194 instructions (-60 %), and the program's dups
from 109 M to 3 M. The edited lookup and interpreter programs are ASan clean with 0 objects live at the end; the edited
compilers write the same C and HTML byte for byte. CPU time was too noisy to show a difference.

By a rough textual count up to 100 other functions of the compiler (`dropWhile`, `delambda`) have the shape of `get`; they were
not edited, so the rule may give a little more.

## 3. Design

**Rule.** The hybrid rule makes `p` owned only when *one path* through the body both consumes a part of `p` and gives a part of
`p` to a recursive call (or to a closure of a recursive function, as today). A path takes one arm of each `if` and `case`. A part given to an
*owned* parameter of a recursive call counts as both.

One walk computes, per parameter, the set of pairs (consumed, recursed) that its paths reach, at most four.

- **Self and mutual recursion:** the existing fixed point; the rule stays monotone.
- **Closures, unknown calls, partial application:** no change; the closure entry is the wrapper.
- **Parts taken from a borrowed value:** views; `Rc.Walk` adds a dup where one is consumed (`Just value`). Exists.
- **Results that hold part of the parameter:** the same dup. Returning the parameter itself makes it owned, as today
  (`List.drop`, `Dict.getMin`).

Still owned: `insertHelp`, `List.map`, `filter`, `List.foldl` with an unknown function, and an `eval` whose `Let` branch consumes
a name and recurses.

## 4. What it must not break

| Risk | Answer |
|---|---|
| Reuse in place | Rebuilding functions consume and recurse on one path. A cell rebuilt only on an exit path (`dropWhile` ending in `x :: xs`) loses its reuse: one allocation per call. |
| Tail calls | `tailBad` covers self calls only. A tail call to another function of the recursive group that gives an owned value to a newly borrowed parameter would need a drop after it. Such a parameter must stay owned: extend the test to the group, only for parameters the new rule frees. |
| Memory freed later | The caller keeps the structure until the call returns, where a unique one was freed node by node. Peak of the compiler: 98 to 99 MB. |
| Stack depth | Unchanged, given that tail call test. |
| FMN_MT | The caller's count keeps the object alive during the call. Fewer atomic counts on shared objects; not measured. |
| RcCheck | No change: it reads `mdOwn` and accepts borrowed scrutinees. My first script made a use after free (a field view whose parent was dropped before the call); the pass tracks view roots, but this needs a fault test. |
| `--no-rc`, JavaScript | No change: the inference runs only inside the Rc pass. |

## 5. Koka and Lean

From memory, not checked against their sources or papers.

- **Lean 4** infers borrowing for parameters, also from "all borrowed" to a fixed point. It owns a parameter when a *projection*
  of it is owned, to prepare reuse (our `FIRMIANA_BORROW_PROJ=1`), so it should own the tree in `get` too. It also owns to keep
  self tail calls.
- **Koka** owns by default so that memory is freed as early as possible; borrowing is an annotation (`^`), not inferred.

I know of neither using a path test. Safety does not rest on it: the counts are placed for whatever the rule decides.

## 6. Recommendation

**Do slice 1.** It passes the limits set (3 % on the compiler, reached on dx0 but not on test1; 5 % on Dict programs).

| Slice | Lines (estimate) | Risk |
|---|---:|---|
| 1. Path rule in a new module `Firmiana.Mono.BorrowPath`, used by `hybridOwned`, with the tail call test; switch `FIRMIANA_NO_BORROW_PATH=1` | about 100 | low: an error costs speed or stack, and wrong counts are caught by RcCheck |
| 2. Tests (below) | about 150 | none |
| 3. Not recommended: borrow in consuming folds | about 60 | +2 % when unique, no gain on the compiler |

**Tests.** Counters in `fbip_check` (`get`, `member`: dups per lookup; `insert`, `map`, `filter`: reuse unchanged); a mutual
recursion of 10 million steps; new shapes in `rcfuzz`; RcCheck fault tests; the self-hosted fixed point. C with such lookups
changes, so the identity references need new expectations.

**Limits.** Executable text at most +0.5 % (the edit gave +0.03 %); compile time at most +1 % instructions on test1 with the
Haskell compiler; no suite program more than 1 % worse. If one limit fails, do not merge.

Scripts (not in the repository): `/home/gordon/claude-tmp/perfborrow`.

## 7. Built (slices 1 and 2)

- `Firmiana.Mono.BorrowPath`: `pathOwned` (the rule) and `groupTailOwned` (the tail calls), used by `Borrow.inferBorrow`.
  `FIRMIANA_NO_BORROW_PATH=1` gives the C of b13460bf byte for byte: checked on the 115 programs of iterbid and itereid, the 50 of
  a3b-identity and the self-hosted compiler (70 MB of C).
- *The parameters the new rule frees* are found exactly: the fixed point of the old rules is computed as well, starting from the new
  one. One case was not in the design: a function that its own group also uses as a **closure** stays owned, because the closure's
  entry would drop the argument after the call.
- The fixed point now steps only the clones that the round before can affect. The result is the same, and it pays for the second one.
- clang does not turn a call through a function value into a jump, with or without this rule: such a recursion needs stack there.

Measured with the compiler, `instructions:u`:

| program | before | after | change | limit |
|---|---:|---:|---:|---|
| self-hosted compiler, test1 cold | 23.977 G | 23.301 G | -2.8 % | |
| self-hosted compiler, dx0 cold | 13.236 G | 12.735 G | -3.8 % | 3 % gain |
| self-hosted compiler, dx0 warm | 8.775 G | 8.433 G | -3.9 % | |
| 2 M `Dict.get`, list values | 1,122 M | 551 M | -51 % | 5 % gain |
| 2 M `Dict.member`, list values | 1,119 M | 548 M | -51 % | |
| interpreter | 163.9 M | 148.5 M | -9.4 % | |
| wordfreq | 875 M | 875 M | same C | |
| the 16 suite programs | | | same C | 1 % loss |
| eight processes reading one dictionary (FMN_MT, 8 workers) | 37.2 M | 11.2 M | -70 % | |
| text of the self-hosted compiler | 19,671,756 | 19,672,988 | +0.01 % | +0.5 % |
| Haskell compiler on test1 | 27.58 G | 26.70 G | -3.2 % | +1 % |

test1 alone stays under the 3 % of the first task, as section 6 said. The edited compilers of section 2 gained a little less on test1
(-2.5 %): the rule also frees other functions of that shape. Both compilers write the same C and HTML.

Tests: gate step `borrowpath` (output = Elm, ASan+UBSan and FMN_DROP_ALL with 0 objects live, ten million steps of mutual tail calls
in 8 MB, and the same without `groupTailOwned`, which must overflow), `fbip_check` path-*, `rcfuzz` shapes (`libshape.path_shape`),
`t1c3/src/T1c3Dict.fmn` (O2, ASan, FMN_CHECK, ThreadSanitizer), and `FIRMIANA_RC_MUTATE=dK`: the owner of a lent view dropped before the
call. RcCheck refuses every one.
