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

# T5-rules: the rules the pilots need, 12 Dec 2026

Everything above describes the skeleton (`5d2a51c8`); this section replaces its tables of pilots and of the UNMAPPED preview.

## Rules

| Rule | What was done |
|---|---|
| String used as a list | By type. A list function at `[Char]` is its `String` counterpart (`t5-names.tsv`, helpers in `lib/T5/String.fic`), otherwise `String.toList` / `fromList` at the boundary; patterns go through `String.uncons`. `length` is `T5.String.length`: code points, not UTF-16 units. |
| Refutable pattern in a record pattern | The match compiler (R6) tests the field. A guarded row that falls through to rows binding variables is split over them. |
| Synonyms | Eta reduced: expanded with a fresh parameter. Pattern synonyms: expanded at the use, in patterns and expressions. |
| Tuples of 4 or more | `( ( a, b, c ), d )`: the first three and the rest, in types, patterns and expressions. |
| Unboxed literals, arithmetic | Plain or sized type, wraparound of the Haskell width; comparisons become `Bool` where `isTrue#` asks for it, else 1 or 0. |
| `Doc`, `ByteString`, `Builder` | Calls to `Kernel.Doc` (27 rows), `Kernel.ByteString` (37), `Kernel.Builder` (18). Not written: `check/stubs` has their types only. |
| R9, R10 | `do`, `>>=`, `<$>`, `<*>` by the block's monad: `chain`, `map`, `andMap` of the type's module. |
| R11 | `traverse` family by monad and container. `mapM_`, `forM_`, `sequence_` stop at the first failure; `traverse_`, `for_`, `*>` collect errors where the instance does (no `*>` of its own). Loops are in `T5.Monad` only. |
| R18 | Member passing: a function generic in a monad gets its class functions as leading parameters. |
| R22 | `State`, and `StateT` over a known monad, through `T5.State`, `T5.StateResult`. |
| R25 | Instances of Functor, Applicative, Monad, Foldable, Traversable are plain functions of the type's module, named after the type on a clash. |

## Checks

`check.py ../bin/elmficHead --all`: 0 failed.

- **Pilots.** All four modules are complete (0 UNMAPPED, 0 PENDING) and compile. `Data.Index` and `Data.NonEmptyList` do so against
  type stubs of `Bytes.Encode` and `Bytes.Decode`; without these only `dZeroBased`, `eZeroBased`, `dList32` and `eList32` are missing. What does not use `Bytes` prints
  what Haskell prints, in C. JavaScript is not tested: the compiler refuses `derive` there.
- **Fixture.** Six modules (`Rules`, `Strings`, `Kinds`, `Monads`, `Names`, `NameUse`), 125 lines equal to Haskell's in C.
- **Port** (`port_diff.py`): 54 entries equal, 5 differ: variable names (3), `derive compare` on `ZeroBased`, and `insertBy` in `sortBy`.
- **Deterministic:** two previews are identical.

## Fully mapped declarations that compile

5,457 declarations in 339 modules (14 kernel modules left aside); **2,860 fully mapped** (no UNMAPPED or PENDING part inside).

| With what | Declarations compiled |
|---|---|
| nothing else: all they use is translated too | 766 |
| the kernels' types as well | 870 |
| everything unmapped assumed (its type, no body) | **2,629 of the 2,860** |

The other 231 need something whose type cannot be written yet: the `Bytes` coders, and the rank 2 types of `Json.Decode`, `Reporting.Task`,
`Terminal.Chomp`, `Type.Unify` and the solvers. "Compiled" is type checking by `elmficHead`; only the pilots and the fixture are run. The assumed check found
defects that the fixture had missed (clashing names, operators of the project, patterns in `let`); `Names.hs` and `NameUse.hs` hold them now.

## UNMAPPED 6,993 -> 2,034, PENDING 21,272 -> 9,495

37 modules have neither (before: 15). Tables: `ficus-tools/t5/survey/t5-preview*.tsv`.

| UNMAPPED | Before | Now | |
|---|---|---|---|
| MagicHash, arithmetic (`Int#`, `Word8#`, `isTrue#`) | } 2,139 | 0 | mapped |
| MagicHash, address (`Addr#`, `ByteArray#`, `State#`) | } | 624 | T5-A2 |
| `Doc` | 1,861 | 16 | |
| `ByteString` | 600 | 38 | |
| String used as a list | 525 | 0 | |
| `IORef`, `MVar`, `ST`, `unsafePerformIO` | 243 | 243 | R24 |
| Template Haskell splices and code in `Q` | | 231 | R13; `embedFiles` 113 |
| refutable record patterns; tuples of 4; synonyms | 153; 92; 197 | 0; 0; 0 | mapped |
| other libraries | | 548 | HTTP 75, template-haskell 58, snap 41 |
| R18: rank 2, GADT, monad variables | | 74 | rank 2 types wait for Stage A1 |
| `coerce` | | 47 | T5-A2 |
| other rules | | 213 | R12 56, R20 48, R10 30, R11 22, R17 19, R3 16 |

| PENDING | Hits | |
|---|---|---|
| R12 | 4,811 | `Data.Map`, `Data.Set` and the rest of the list functions |
| R23 | 3,458 | `IO` |
| R16 | 421 | `show` |
| R13 | 420 | quasiquotes, `[ascii\|` 374 |
| R14 | 328 | numbers other than `Int` |
| R15 | 56 | `Char` functions |
| R11 | 1 | |

## Recursion over `String.uncons`: quadratic

`fic_us_uncons` copies the rest of the string (`runtime/fic_ustring.h:438`), so each of these takes time quadratic in the string's length. `t5`
notes 28; read in the source, 24 are real:

- **Whole texts (10), the ones that matter.** Seven are the same search, `breakOn`: `Ficus/Mono/Concurrent.hs:140`, `ExternAsync.hs:214`, `Io.hs:132`,
  `Loop.hs:112`, `FfiBuilderCheck.hs:41`, `terminal/src/WasmYield.hs:79`, `WasmYieldO9.hs:35`. Also `replace` (`WasmReactor.hs:119`), `subst` over the
  vector template (`Ficus/JsVector.hs:115`) and `fileValues` (`Ficus/Mono/WebFile.hs:87`).
- **Literals, shaders, `elm.json` (4):** `Json/Encode.hs:111`, `AST/Utils/Shader.hs:74`, `Mono/Spec/Base.hs:247`, `Make.hs:681`.
- **Short strings (10):** names, one line or one condition: `AST/Constraints.hs:87`, `Derive.hs:157`, `Members.hs:65`, `Ficus/JsEqCheck.hs:85`,
  `Mono/CGen/CText.hs:279`, `Mono/Inline.hs:676`, `Mono/Spec/Main.hs:178`, `GuiApp.hs:135`, `HostReactor.hs:79` and 83.
- **Not real (4):** `Mono/ListFuse.hs:165` and 176, `Mono/RowShape.hs:33`, `Reporting/Error/Syntax.hs:5090` recurse over types or other data.

The seven copies of `breakOn` could become one helper over `String.indexes`. A `String.uncons` that shares the rest (a slice) would remove the problem in one place; otherwise the first group needs overrides.

## To decide

1. **R18 against STYLE.md section 8.** The style asks for functions as arguments but calls a module per monad bad; the design has `M.chain`. The design was followed.
2. **R25:** plain functions in the type's module, not attached members.
3. **`*>` in a monad variable** (`Data/Map/Utils.hs:248`, 258; 4 hits): it may stop or collect, so it is UNMAPPED. Proposed: the instance's `*>` as one more member argument.
4. The kernels' function names (`Kernel.Doc.hang` ...) are a proposal; they are in `t5-names.tsv` only.

# T5-rules2: containers, numbers, characters, `show`, 12 Dec 2026

Branch `feat/t5-rules2` from `afe6bd95`. Decided before: `M.chain` stays (STYLE.md section 8 says so now), instances stay plain functions, the
`Kernel.*` names stand. This section replaces the counts and the UNMAPPED and PENDING tables above.

## Rules

| Rule | What was done |
|---|---|
| R12 | `Data.Map`, `IntMap`, `Data.Set`, `IntSet` and `Data.Map.Utils` are `T5.Map` and `T5.Set` (over `Dict` and `Set`, started from the port); merge tactics, traversals with a key, `Foldable` at both. The remaining functions of lists, `Maybe`, `Either`, pairs. A type variable used as a key is `comparable` in signatures, also where Haskell has no `Ord`. |
| R14 | By type: `Int`, sized, `Integer` (`T5.Integer`, over the core package's `BigInt`), `Double`. `fromIntegral` wraps as in Haskell; `div`, `mod`, `quot`, `rem`, shifts by any count, bits, bounds, ranges at `Int`, sized types and `Char`. |
| R15 | `T5.Char`: Haskell's character tables (Elm's functions know ASCII only). |
| R16 | `show` at built in types, lists, strings, tuples, `Maybe`, `Either`, maps and sets (`T5.Show`). Not at project types with a derived `Show`: 13 left. |
| R13 | `[ascii\|`, `[keyword\|`, the name literals, `$(Crash.crash 'f)` and `$(Map.require 'f)` with their module and line. |
| R17 | A written `==` that compares all fields is dropped: Ficus's `==` does that. |
| R18 | `*>` in a monad variable is one more argument. |
| R20 | `[n ..]` and `repeat x` get their length from the lists they go with. |
| none | A module without declarations gets `noDeclarations : ()`, because Ficus wants at least one. |

**A record type with an `Ord` instance is now a constructor around a record** (R3 made it an alias): `ModuleName.Canonical`, `Pkg.Canonical`,
`Facts.UseFact`. Ficus compares records by field name, Haskell by field order, so the order of maps, and with it the output, would have differed without an error.

Derived order is the same as Haskell's for `Bool`, `Ordering`, `Maybe`, `()` and constructors; not for `Result` (`Err` is the greater) and records. t5 reports
those (R17). `Bool`, `Order` and `()` cannot be keys in Ficus: 8 hits.

**Costs that differ:** `T5.Map.size`, `findMin`, `lookupMin` and `minViewWithKey` are linear. A loop that takes the least key each time becomes quadratic.

**HIE files share types** that differ only in variable names, so a function's type can carry another function's variables. Generic calls and
`T5.Settle` (local functions without a signature, used at one type) now match variables by position.

## Checks

- **Fixture:** eleven modules, 373 lines equal to Haskell's in C (before: 125). New: `Maps`, `Lists`, `Numbers`, `Chars` (all characters but the surrogates),
  `Empty`. It found about 15 defects in the new rules and the library.
- **Complete, and compile in the assumed check:** `Canonicalize.Pattern`, `Canonicalize.Type`, `Optimize.DecisionTree`. Not run yet: they need the modules they import.
- `Type.Occurs` (19 places) and `Type.Instantiate` (22) have nothing UNMAPPED. Each needs R23 only: they work in `IO` on `UF.Point`.
- `check.py ../bin/elmficHead --all`: 0 failed, 16 minutes on a busy machine. Two previews are identical.
- **Port** (`port_diff.py`): the pilots as before. `Canonicalize.Pattern`, `Canonicalize.Type`, `Optimize.DecisionTree`: the differences looked at are names and changes
  between 0.19.1 and 0.19.3.

## Counts

5,422 declarations in 338 modules (15 kernel modules left aside).

| | T5-rules | Now |
|---|---|---|
| fully mapped declarations | 2,860 | **4,318** |
| modules without UNMAPPED or PENDING | 37 | **157** |
| compile with nothing else | 766 | **1,368** |
| compile with the kernels' types as well | 870 | **1,499** |
| compile with everything unmapped assumed | 2,629 | **4,025** |
| UNMAPPED | 2,034 | 1,733 |
| PENDING | 9,495 | 3,583 |

| UNMAPPED | Hits | |
|---|---|---|
| other libraries | 498 | HTTP 75, template-haskell 72, snap 41, bytestring 38, exceptions 28 |
| MagicHash, address; `coerce` | 641 | T5-A2 |
| `IORef`, `MVar`, `ST`, `unsafePerformIO` | 251 | R24 |
| R13 splices | 143 | `embedFiles` 121 |
| R18 | 50 | GADT 19, rank 2 types 9 |
| R10 | 30 | `InputT`, `Snap`, `Identity` |
| R17 | 23 | written `Eq` 10 (the string types), `Bool` as a key or compared 11 |
| R12 | 23 | code on the nodes of `Data.Map` (`NonEmptyMap`) |
| R14 | 21 | 32 bit `Float` 7, bits of `Integer` |
| R3 16, R16 13, R20 9, others 15 | 53 | |

| PENDING | Hits | |
|---|---|---|
| R23 | 3,564 | `IO` |
| R13 | 14 | `[b\|` 10, `[table\|` 2, `[builder\|`, `[fsm\|` |
| R14 | 5 | C types in `IO` code |

## Found: the compiler's type checking time is exponential in the local definitions

`ficus-tools/t5/check/issues/let-time/LetTime.fic`, without any t5 output: a local definition that uses a custom type with `derive compare` as a `comparable`
makes the compiler (`elmficHead`) about 1.6 times slower for **every** local definition checked after it in the same `let`. 14 of them: 0.25 s;
17: 1.1 s; 19: 2.7 s. With `Int`: 0.04 s always.
Names decide which definitions are checked after it (shorter names first), so the count alone does not show it.

In the port this would stop the build: 26 functions, all in `Ficus/Mono` and `Ficus/JsElab` (`Known` 7, `Spec.*` 10, `Hoist*` 4, ...), each take more than 8 s
to check; some of their modules took minutes. `IterState.stateProgramWith` was reduced to this cause; that the others have the same one is assumed, not checked.
`check/assumed/held.py` lists them; in the assumed check they, and two functions that take the compiler's own String apart, count with their signature only.

# T5-IO: `IO` becomes `Task`, the persistent store, 12 Dec 2026

Branch `feat/t5-rules2` with ficus `e96a6a93` merged (T5-A1r, T5-A4, the harness). The rules are in `STYLE.md` section 8. This section
replaces the counts above. No rule needed a change of the Ficus language.

## Rules

| Rule | What was done |
|---|---|
| R23 | `IO a` is `Task Error a` (`T5.IO`); `Error` is an `IOException` or an exit. `catch`, `try`, `handle` and `throwIO` go by the type of the exception (condition `exc:T` in the name table): `IOException`, `SomeException`, `ExitCode`; other types are UNMAPPED. |
| R23, kernel | `t5-io.tsv` is the one table: module, name, `Kernel.IO` name, Ficus type. `t5 kernel-io` writes `Kernel.IO` with these types and no bodies, against which everything is type checked. |
| R16 | `show` at project types that derive `Show`: a generated `showsPrecT` in the type's module. Nothing is left of R16. |
| paths | `System.FilePath` is `T5.FilePath` (Posix). |
| `Data.Vector` | the functions that the two stores and `Type.Solve` use. Type checked only; no program runs them yet. |
| literals | The type of an overloaded literal is the one of its `fromString` or `fromInteger`: HIE files list several, in any order. |
| names | A monad's function that the source does not write takes the alias that the module is imported under (`UF.chain`). |

**The store.** The translation uses `Type.Store.Persistent`. The cabal flag `persistent-types` chooses it when the HIE files are built, so the
names of `Type.Store` resolve to it; t5 has no special case. Built without the flag, 850 more places are UNMAPPED.

## Checks

- **`check/store`:** `Type.Store.Persistent`, translated, prints the same 3,635 lines as both Haskell stores.
- **`check/io`:** a whole program with a kernel written for the test, 22 runs: stdout, stderr and exit code equal to Haskell's. It covers effects, order,
  exit codes, failures inside `catch`, `try`, `finally`, `bracket`, and loops.
- **Loops:** 12 forms, 1,000,000 rounds each, with a 256 KB stack; peak memory does not grow with the rounds, at `-O0` either.
- **Fixture:** 2,591 lines equal to Haskell's in C.
- **`check.py ../bin/elmficHead --all`:** 0 failed, about 4 minutes (before: 16).
- **Gate step `t5`:** all equal, 4 modules, 23 functions, 2,284 cases.
- **Port** (`port_diff.py`): `Type.Occurs` and `Type.Instantiate` have the same declarations as the port, none only on one side. They differ in the names of the monad
  (`Check` and `UF.ok`; `UF.STUF` and `UF.wrap`), of the map, and in what 0.19.3 changed.

`Type.Occurs`, `Type.Instantiate`, `Type.Unify`, `Type.Solve` and the store have nothing UNMAPPED or PENDING, and type check with the rest assumed. Only the store has
been run: the others need `AST.Prim.Name`, a kernel module.

**The slow `let` does not appear with output to C** (`LetTime`: 0.77 s, against 5.4 s with output to JavaScript or none). `--all` now compiles one program that
imports every module with `--output=main.c`, so the 26 functions are checked with their bodies. `--slow` goes back to the old way.

## Counts

| | T5-rules2 | after the merge | Now |
|---|---|---|---|
| declarations / modules | 5,422 / 338 | 5,522 / 345 | 5,499 / 344 |
| fully mapped declarations | 4,318 | 4,381 | **4,904** |
| modules without UNMAPPED or PENDING | 157 | 161 | **196** |
| UNMAPPED | 1,733 | 2,635 | **1,785** |
| PENDING | 3,583 | 2,690 | **14** |
| compile with nothing else | 1,368 | | 1,497 |
| compile with the kernels' types as well | 1,499 | | 1,706 |
| compile with everything unmapped assumed | 4,025 | | 4,761 |

"After the merge" was built with the mutable store. The 14 PENDING are the quasi quotes of R13.

| UNMAPPED | Hits | |
|---|---|---|
| MagicHash, address; `coerce` | 642 | T5-A2 |
| other libraries | 611 | `IORef`, `MVar`, `ST` 186, HTTP 75, template-haskell 55, snap 41, bytestring 38 |
| R13 splices | 143 | `embedFiles` 121 |
| R23 | 102 | terminal colours, the repl, temporary files and handles of `run`, `gui` and `test`, HTTP handlers, publish |
| R22 | 84 | `StateT` over the store's monad in `Type.Type` (most), the repl |
| R18 | 44 | GADT, rank 2 types |
| R10, R12, R14, R17 | 108 | `InputT`, `Snap`; nodes of `Data.Map`; 32 bit `Float`; written `Eq`, `Bool` keys |
| others | 51 | |

## Limits

- **Loops in the store's monad and in `State`** stand on the C compiler turning calls in tail position into jumps. At `-O1` 1,000,000 rounds run in 256 KB; at `-O0`
  they overflow an 8 MB stack (100,000 do not). `IO` does not have this limit.
- **Uncaught failures** print as in GHC, but without the backtrace that GHC 9.10 adds.
- **`Bool` as a key (8) or compared (3)** was left out: it is not small, the key types of the maps would change in every signature. Simplest in Haskell: a type with two
  constructors and a derived `Ord` (`ManagerTable`, `Spec/Main`, `Spec/Phases`, `Spec/Resolve`; compared in `Facts`, `Modules`, `FicusTest/Find`).
- **`Type.Type`** has 91 places left, most from `StateT` over the store's monad. In Haskell a plain state of the store's monad would remove them.

# T5-K1: the text and byte kernels, and the first pilots that run, 12 Dec 2026

Branch `feat/t5-k1` from `073142bd` with T5-A2 (`f3ac32bb`) merged. No change of the language and none of the Haskell sources was needed.

`ficus-tools/t5/kernel/`: 22 modules by hand and `t5_text.c` (FFI: compare, slices, search, formatting), 3,400 lines without the empty ones.
`AST.Prim.*`, `Data.Utf8`, `String`, `Bytes`, `Bytes.Cursor`, `Chomp`, `Keywords`, `Encode`, `Decode`, `Literals`, `Parse.Primitives`,
`Elm.String`, `Json.String`, `Kernel.ByteString`, `Builder`, `Keyword`, `Scientific`, and `T5.StateM` (`StateT` over the store's monad).

## Checks

`ficus-tests/t5/kernels.py`, part of the gate step `t5`. The cases (`ficus-tests/t5/kernels/*.hs`) are written once, in Haskell; t5 translates them
and all modules they use, and both programs must print the same lines. So the translation of each kernel call is tested as well.

- 247 lines, all equal. Kernels: empty, ASCII, 2 to 4 byte characters, invalid UTF-8, texts of 42 KB; `Chomp` over every character.
- **P-pure:** `Optimize.DecisionTree` on 5,000 random sets of patterns, its encoder and decoder, `Data.Bag`, `Index`, `NonEmptyList`, `OneOrMore`.
- **P-uf:** 6,000 random sessions and one large type through `Type.Instantiate`, `Unify`, `Occurs`, `UnionFind` and the readout of `Type.Type`.
- Nothing of the translated text was corrected by hand: each difference became a rule or a fix in a kernel.

`kernels.py --bench` (not a gate), at the larger size; Haskell `-O1`, Ficus through `gcc -O2`; the start of the program is taken off. Machine not idle.

| Case | Size | Haskell s | Ficus s | Ficus / Haskell |
|---|---|---|---|---|
| names in a `Map` | 400,000 | 1.34 | 0.88 | 0.65 |
| `String` | 800,000 | 0.92 | 0.40 | 0.44 |
| `Builder` | 1,600,000 | 0.38 | 1.17 | 3.1 |
| `Bytes.Encode`, `Decode` | 400,000 | 0.62 | 0.54 | 0.88 |
| `Parse.Primitives` | 160,000 | 4.64 | 2.54 | 0.55 |
| `DecisionTree` | 20,000 | 0.83 | 1.41 | 1.7 |
| unify, one large type | 4,000 | 5.39 | 0.58 | 0.11 |
| unify, many small sessions | 40,000 | 0.71 | 3.52 | 4.9 |
| `ByteString` | 1,600,000 | 0.31 | 0.28 | 0.90 |
| `Elm.String` | 800,000 | 2.09 | 0.72 | 0.35 |

Four times the size takes four to eight times as long in Ficus: no quadratic loop. In the small unify sessions 42% of the time is `fic_free_slow` of the runtime.

## Rules

- Quasi quotes of `Literals`, `Keyword` and the name types; string literals at the name types, as values (`ascii`) and as patterns (through the constructors).
- `coerce` through newtypes; `==` of `ByteString` by `Kernel.ByteString.equal`; `StateT` over the store's monad by `T5.StateM`.
- **A fallback of `oneOfWithFallback` that has work to do** becomes a function (`oneOfElse`). In the loop `[... items (x : done)] (reverse done)` Haskell computes the
  reverse once; Ficus made it at every item and the continuations kept it: 1.5 GB for 8,000 definitions. `chompCaseEnd` and `chompLetDefs` have this form.
  The same can be in any project function with an argument that it uses in one branch only; only a larger size shows it.

PENDING 14 -> 0, UNMAPPED 955 in all; 4,876 of 5,261 declarations are fully mapped and 3,865 compile with the real kernels.

## Differences that stay

- A `String` of the compiler holds valid UTF-8 only: invalid bytes are repaired where Haskell keeps them. The parser checks a file before it makes a name, so this should not be reachable (not proved).
- `toString` of `utf8-string` gives U+FFFD for U+FFFE and U+FFFF; `Kernel.ByteString.toString` does the same, `toText` does not.
- Top level values are computed at the start of a Ficus program (0.8 s for the texts of the cases). A large table in the compiler costs its time in each run.

## At the merge with T5-K2

Its `Kernel.IO`, `Kernel.Doc` and `Builder.File` take the place of those in `check/stubs` (types only). The stubs of `Kernel.Builder`, `ByteString`, `Keyword` and
`Compiler.Bytes.*`, and `check/assumed/string_names.py`, have no use in `--all` any more.

# T5-A5: a build path without threads (12 December)

Branch `feat/t5-a5` from `feat/t5-a2` f3ac32bb. Cabal flag `sequential` (off):

    cabal build exe:ficus -fsequential --builddir=dist-newstyle/sequential

No CPP: the flag chooses `src/sequential` in place of `src/threaded`, which hold the same four modules with the same API. What
they share (`Context`, `ContextException`) is `src/utils/ThreadSafe/Context.hs`.

| Module | threaded (default) | sequential |
|---|---|---|
| `ThreadSafe.Fork` | a thread and an MVar | a deferred action, run at its first `await`; result or exception kept; `await` of a running one is a crash |
| `ThreadSafe.Cell` (`new`, `newEmpty`, `read`, `take`, `put`) | MVar | IORef; `read`/`take` of an empty cell and `put` into a full one crash |
| `ThreadSafe.Progress` (`Reporting`'s two tracked phases) | Chan, `forkIO`, `timeout` | each message printed when sent |
| `ThreadSafe.Writes` (`File.Writer`) | a thread per write, one lock per path | each write at once; the first failure raised at the end of `withWriter`; no locks |

For the port, the translator takes `src/sequential`. The awaits nest as deep as the longest import chain (GHC's stack grows;
Ficus must have the stack for it). Package downloads and builds run one after the other.

## Every fork and where it is awaited

| Fork | Awaited |
|---|---|
| `Build.fromExposed` roots (`crawlModule`) | same function, `mapM_` and then all of `statuses` |
| `Build.crawlDeps` (also from `crawlRoot`, the REPL) | same function, `mapM_` |
| `Build.crawlRoot` `LInside` | at once |
| `Build.fromExposed`/`fromPaths`/`fromRepl` `checkModule` | same function, `traverse` over all |
| `Build.fromPaths` `crawlRoot`, `checkRoot` | same function |
| `Build.findRoots` `getRootInfo` | same function |
| `Build.loadInterfaces` `loadInterface` | same function |
| `Details.loadInterfaces` | `Build.checkMidpoint`/`checkMidpointAndRoots`, every branch |
| `Details.loadObjects` | `Generate.finalizeObjects` |
| `Details.verifyDependencies` `verifyDep` | same function (outside the registry lock, as before: the threaded build releases it at once too) |
| `Details.build` `crawlModule`, `compile`; `crawlImports` | same function |
| `Generate.loadObject` | `rootMains`, `finalizeObjects` |
| `Generate.loadTypesHelp` | `loadTypes` |
| `Solver.initEnv` `Http.getManager` | inside the registry lock, before any branch |
| `Details.initEnv` `Solver.initEnv` | **was not** awaited when `elm.json` was bad. Now no fork: the outline is read, then the registry |
| `Generate.debug` | the objects were not awaited when `loadTypes` failed. Now `finalizeObjects` comes first |

A consequence of the second to last: a bad `elm.json` no longer starts a registry update (before, it raced the exit).

## Globals made with `unsafePerformIO` (not changed)

16 `IORef`/`MVar` values. "Cell" = a kernel cell of Ficus; "argument" = passed down instead.

| Value | Set / read | Proposal |
|---|---|---|
| `Flags.typedOutputRef` | once by the command / `Build`, `Details` | argument: a field of their `Env` |
| `Flags.extraSrcDirRef`, `overlayOnlyPkgsRef`, `corePackagesRef` | once / `Build`, `Details` (IO) | argument: the same record |
| `Flags.stuffSuffixRef` | once / `Root.getStuff` | argument of `getStuff` |
| `Flags.keepModulesRef` (and the value `ficusChecks` read from it once) | once / pure code in `Canonicalize.Expression`, `.Pattern`, `Parse.String` | cell, written once before the first read: an argument would cross the parser and canonicaliser |
| `Ficus.JsonMode.flag` | once / `Reporting`, `File.readBytes` | cell, written once |
| `Ficus.Mono.Facts.registry`, `Modules.registry` | each typed module appends / `Make` takes all | cell (append), or argument: results of the build |
| `Details.surrogatesRef` | package threads / `badBuild` | argument: part of the module's failed result |
| `Ficus.ParserCompat.added` | `Details` / `Build` | argument: part of `Details`, or cell |
| `Parse.ElmStrict.strictThreads`, `Parse.RangeSugar.ficusThreads` (keyed by `ThreadId`) | around one parse / parsers | argument: a field of the parser state; no thread ids then. Safe in the sequential build: no await inside a parse |
| `Root.elmHomeWarned` | `Root` (one warning) | not needed if the warning is given once at start; else cell |
| `WebHtml.rerun` | `Make` | not needed: a return value of `Make` |
| `ThreadSafe.Writes.pathLocks` (was `File.pathLocks`) | threaded writes | not needed: not in the sequential build |

Besides these: about 40 `unsafePerformIO (lookupEnv "FICUS_...")` switches, and two uses that are not globals
(`Type.Store.Mutable.run`, which the persistent store replaces; `Json.String.fromComment`).

## Out of scope: the dev server

`terminal/src/Develop*` (`ficus reactor`) needs `snap-server`, which serves each request on its own thread, and
`Develop.Socket` forks a reader thread beside a 5 s ping loop (`threadDelay`) per websocket. A Ficus version needs an HTTP
server and a websocket kernel on an event loop, or `reactor` stays out of the self-hosted compiler. `worker/` (not built
by any step) got `../src/threaded` as a source directory.

## Threaded against sequential

- Typed corpus and type cases (`ficus-tools/t5a4/compare.py identity`): 871 projects (193 rejected), 17,519 output files, texts
  and exit statuses: 0 differ.
- `ficus-tools/t5a5/identity.py` (give both binaries the same file name): the examples (64, 5,762 files), 8 of them with their
  packages built from source (806 files), and the error cases (missing module, import cycle, type errors in two modules,
  corrupt `i.dat`, `o.dat`, `.elmi`, `.elmo`, `d.dat`, plain and JSON): 0 differ.
- The one visible difference is the progress counter: threads report both "cached" messages before the first "built", so
  they print `Verifying dependencies (0/2)`; without threads each package is finished before the next, and the first count
  shown is `(1/2)`. The same holds for any count. With downloads, packages are also fetched one at a time.
- A corrupt `.elmi` ends both builds with `Error from `A` should have been reported already` (`Build.addInside`), after the
  "Corrupt File" message.
- Gates `cache`, `pkgfix`, `elmmode`, `jsid`, `e1p-identity` pass with both binaries (`e1p-identity` against the build of the
  merge base e96a6a93).


## Compile time

`ficus-tools/t5a4/compare.py time` on `corpus/pkgs-sample` and `corpus/apps`, one round (highest load 7.47), 12 December.
T5-A2 is the build before this change.

| build | wall s | CPU s | 10^9 user instructions |
|---|---|---|---|
| T5-A2 | 1042.8 | 913.1 | 3092.4 |
| threaded | 1041.8 (-0.1 %) | 911.5 (-0.2 %) | 3088.6 (-0.1 %) |
| sequential | 1234.9 (+18.4 %) | 827.0 (-9.4 %) | 3013.5 (-2.5 %) |

The sequential build does less work and takes longer, because nothing runs side by side.

The error cases give the same output, byte for byte, with the T5-A2 and the threaded build, so the corrupt `.elmi` crash
above is older than this change.

# T5-A7: the changes of "Slice T5-A7"

Branch `feat/t5-a7` from `feat/t5-a5`. The slice's list is in the notes of `feat/t5-rules3`.

## Changed

- Parser modes: `_modes` in the state of `Parse.Primitives` (`Modes`, one word: the Elm mode, `.fic` syntax, `..` seen);
  `ElmStrict.withMode` and `RangeSugar.withFicus` set it, no `IORef`, no `ThreadId`. The hand-written kernels
  `Primitives.fic`, `AST/Prim/Module.fic` and `Kernel/Keyword.fic` carry the field.
- Cells: a surrogate literal in a package is a `Status` of `Elm.Details`; the second run of `WebHtml` is a result of
  `Make`; `--dom-recover` is an argument down to `JsDomPatch` (no `setEnv`; the variable is still the default);
  `Flags.ficusChecks` takes `()`. No other pure top level value read a cell.
- `Direction = Sub | Cmd` in place of `Bool` keys; `Int` keys in the three `sortOn` of a `Bool`.
- Endless lists and values that need themselves: `Derive`, `Type.Dump`, `KnownAlt`, `Print`, `LeafSplit.analyse`,
  `Spec.Base.Src` (`srcGroup`, `srcAllLocals`).
- Guards: `RowShape` `inner`, `Hoist` `ben` and `ev`.
- `Build.DocsGoal` is a record; `collectLambdas` returns `(a, b, cs)`.
- `Terminal.*` has no GADT or existential type (`Terminal.command`); `Terminal.app` takes the arguments.

`ficus-tools/t5a7/cli.py` compares the help texts and argument errors of two binaries.

## Not done

- `Reporting`: `catch` at `IOException` and `ExitCode` only would change what an internal error prints (a corrupt
  `.elmi` ends in one).
- `Ficus/ResolveTrace.hs`: the lines would have to travel through the results of compile and `Build` to `Make`, for a
  trace that only tests read.
- `Terminal/Helpers.hs` (`unsafePerformIO` in the parsers of package arguments): the whole argument reader would be in
  `IO`; only `install`, `diff` and `bump` use them.

## Against the build before (`feat/t5-a5` ba29d08f), 12 December

- Typed corpus and type cases (`compare.py identity`), threaded and sequential: 871 projects, 17,519 output files: 0 differ.
- `identity.py`, each variant against itself before: examples (5,762 files) and cold builds (806 files) 0 differ. The one
  difference is the corrupt `.elmi` crash: the line number in `Build.addInside` (1432 to 1431) and GHC's backtrace under it
  (`throw` at `Reporting.hs:447` where it showed `throwIO`; apparently because `Main` no longer uses `withArgs`).
- `cli.py`, 79 command lines: only the commit in the version text differs.
- Parse alone (9,884 `.elm` files, 133 MB, 15 passes, three alternating runs): lowest 4.91 to 4.96 s before, 5.05 to 5.20 s
  after, about 3 % slower. The state of the parser has one field more.
- Compile time, one round (highest load 6.51):

| build | wall s | CPU s | 10^9 user instructions |
|---|---|---|---|
| threaded before | 1015.3 | 887.5 | 3095.0 |
| threaded | 1009.8 | 882.4 | 3098.9 (+0.1 %) |
| sequential before | 1202.7 | 804.1 | 3018.3 |
| sequential | 1201.2 | 801.3 | 3019.3 (+0.0 %) |

The gate step `t5` failed since T5-A5 (`ThreadSafe.*` is in `src/threaded`, which `ficus-tests/t5/kernels.py` did not
search); fixed here.
