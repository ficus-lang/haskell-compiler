# T5-skel: translator skeleton, results

Branch `feat/t5-skel` from `ficcus` `62395076`, 11 Dec 2026. Tool: `ficus-tools/t5` (see its README). Compiler used: `bin/elmficHead`.

## Survey (exact; replaces section 1 of the design, which was at `af71a00e`)

353 modules, 98,353 lines, 5,089 top level signatures. By group: `Ficus/*` 27,110, `Reporting` 13,216, builder 8,933, terminal 8,589,
`Type` 8,049, `src/utils` 5,540, `Parse` 5,461, `Canonicalize` 5,126, `AST` 4,084, `Elm` 3,471, `Generate` 3,174, `Optimize` 2,133, `Json`
1,340, `Data` 1,047, `Nitpick` 830, `Compile` 250.

| Construct | Hits | Construct | Hits | Construct | Hits |
|---|---|---|---|---|---|
| `data` / `newtype` / synonym | 575 / 59 / 123 | `do` | 2,424 | `Data.Map` / `Set` uses | 2,423 / 804 |
| record fields / update | 854 / 466 | `<$>`, `fmap` / `pure`, `<*>` | 760 / 2,786 | list functions | 1,619 |
| `where` | 690 | `>>=`, `>>` | 455 | MagicHash names and literals | 3,455 |
| guarded right sides / pattern guards | 1,927 / 576 | `traverse` family | 919 | quasiquotes / splices | 435 / 226 |
| `case` / `if` | 3,645 / 1,414 | list comprehensions | 1,121 | `IORef` / `MVar` / `ST` | 97 / 62 / 61 |
| `let` / lambda | 1,197 / 1,652 | sections / `.` | 281 / 456 | exceptions | 191 |
| instances (Eq 18, Ord 17, Functor 16) | 89 | infinite ranges, `iterate`, `repeat` | 164 | **tuples of 4 or more** | **111** (21 files) |

Not as the design says: there are tuples of four and more (it found none); Elm allows three. `fixity` declarations: 2, pattern synonyms: 3.

**Recursion.** 6,597 functions (top level and local). Call graph: 820 self recursive, 126 mutual groups (539 functions; largest
`Ficus.Mono.CGen.Expr` 26, `Parse.Expression` 23, `Type.Constrain.Expression` 21, `Generate.JavaScript.Expression` 20). Tail calls: 314
self, 21 mutual groups (62 functions): `Reporting.Error.Syntax` 10, the rest 2 to 4. `do` blocks are opaque to the tail call graph,
because R9 puts the last statement into a continuation.

## HIE coverage

**The assumption of section 4 is false as written:** GHC 9.10 expands `do` blocks while type checking, so HIE has a type for only 15 of the
2,424 `do` nodes, and for 0 of 8 in `Parse.Number` and 0 of 2 in `Canonicalize.Pattern`. HIE never has types for applications.
**It can be used all the same:** the leaves have their instantiated types, and `T5.Types` computes the block's type from them by
applying known function types, without inference. That gives 2,423 of 2,424 (the last one has a direct type): **complete, 8 of 8 and 2 of 2 in
the two modules.** Checked two ways: 14 of 14 equal HIE's own type; 7,554 of 7,555 statements have their block's monad (the other is a library
synonym of `IO`). The parser leaves operator chains nested to the left, so fixities are resolved first (`T5.Fixity`).

## Translation

Implemented: R1 to R8, R17, R19 to R21, with section 9.3's forms. Beyond the rule texts:

- **R6:** exhaustiveness and redundancy are computed (Elm rejects both); fall through code used more than once becomes `next ()`.
- **R7:** a value used on some paths only is evaluated on exactly those paths: moved into the one branch, repeated when small, or a
  function of `()` evaluated in each branch. Leaving it strict with a note, as first done, hung the fixture.
- **R21:** `maybe`/`fromMaybe` with a default that is more than a name, literal or constructor become a `case`, for the same reason.
- **R8:** `f $ x` stays `f <| x` (the port's form) unless `x` is atomic.
- **R17:** in a written `compare` member the other type's `compare` is `Basics.compare`.
- `String` is not a list in Ficus: a list function, pattern or literal at `[Char]` is UNMAPPED, found by type.
- A local signature with type variables is dropped (R26).

**Checks.** `check.py`: the pilot modules; a fixture with one use of every implemented rule and laziness traps, 27 lines equal to Haskell's
in C. Whole compiler: every declaration without holes, 1,014 names in 168 modules, compiles with `elmficHead`. Output is deterministic.

| Module | Declarations | Result |
|---|---|---|
| `Data.Bag`, `Data.OneOrMore` | 9, 9 | complete, compiles |
| `Data.Index` | 16 | 11 compile; left: `indexedTraverse`, `indexedForA`, `indexedZipWithA` (generic in the applicative, R18), `dZeroBased`, `eZeroBased` (R10, `Bytes`) |
| `Data.NonEmptyList` | 9 | 4 compile; left: instances Functor, Foldable, Traversable (R25), `eList32`, `dList32` (R9, `Bytes`) |

The parts left are UNMAPPED or PENDING, so the full translation of those two is rejected, as designed. The subset has been compared with
Haskell in C only: the JavaScript output does not support `derive` yet.

**Against the port** (`port_diff.py`, 0.19.1): 52 entries (signatures, types, values) equal token by token, 3 differ, none a rule defect:
`ZeroBased` has `derive compare` (R17; the port dropped `Ord`); `sortBy` uses `insertBy` where the port sorts again (same result; the
helper is `T5.List.insertBy`); `OneOrMore.map` has other variable names. Only in the translation: the `Bytes` coders (drift: `Binary`
instances in 0.19.1), and functions the port left out (`Bag.map`, `fromList`, `add`, the generic traversals). Only in the port:
`NonEmptyList.map` and `foldr`, which are the instances.

**Time.** No work per module, except `insertBy`; all of it went into the rules. A run takes 4.6 s, nearly all of it loading the 353 modules;
the four modules themselves take 20 to 30 ms each.

## UNMAPPED preview (339 modules, 14 kernel modules left aside): 6,993, and 21,272 PENDING on unimplemented rules

| # | Hits | Rule | Construct |
|---|---|---|---|
| 1 | 2,139 | A2 | MagicHash outside the kernel modules |
| 2 | 1,861 | none | ansi-wl-pprint (`Doc`) |
| 3 | 600 | none | bytestring |
| 4 | 525 | R15 | `String` used as a list |
| 5 | 243 | R24 | `IORef`, `MVar`, `ST`, `unsafePerformIO` |
| 6 | 153 | R3 | refutable pattern inside a record pattern (`MExpr _ (MCall ..)`) |
| 7 | 113 | R13 | splices of `embedFiles` |
| 8 | 107 | R18 | eta reduced synonyms (`type M = State S`, used as `M a`) |
| 9 | 92 | R3 | tuples of 4 or more |
| 10 | 90 | none | pattern synonyms (`Dev`, `Prod`) |

A hit that hides others (a `do` block, a type) still reports what is inside it. 15 modules have neither UNMAPPED nor PENDING parts.

## For the design

1. Rows 4, 6, 8 and 9 need a decision or a rule: `String.toList`/`uncons` at the boundary or a Stage A change; a `case` on the record's
   fields for row 6; eta expansion for row 8; nested tuples or records for row 9.
2. `Doc` (row 2, and 4,505 PENDING string literals at type `Doc`) is the largest item: a Ficus `Doc` module belongs on the kernel list.
3. Not done here: the harness (section 5) and `t5-overrides`.
