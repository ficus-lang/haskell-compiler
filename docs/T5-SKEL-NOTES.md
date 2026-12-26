# T5-skel: translator skeleton, results

Branch `feat/t5-skel` from `ficcus` `62395076`, 11 Dec 2026. Tool: `firmiana-tools/t5` (see its README). Compiler used: `bin/elmficHead`.

## Survey (exact; replaces section 1 of the design, which was at `af71a00e`)

353 modules, 98,353 lines, 5,089 top level signatures. By group: `Firmiana/*` 27,110, `Reporting` 13,216, builder 8,933, terminal 8,589,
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
`Firmiana.Mono.CGen.Expr` 26, `Parse.Expression` 23, `Type.Constrain.Expression` 21, `Generate.JavaScript.Expression` 20). Tail calls: 314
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
- `String` is not a list in Firmiana: a list function, pattern or literal at `[Char]` is UNMAPPED, found by type.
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
2. `Doc` (row 2, and 4,505 PENDING string literals at type `Doc`) is the largest item: a Firmiana `Doc` module belongs on the kernel list.
3. Not done here: the harness (section 5) and `t5-overrides`.

# T5-rules: the rules the pilots need, 12 Dec 2026

Everything above describes the skeleton (`5d2a51c8`); this section replaces its tables of pilots and of the UNMAPPED preview.

## Rules

| Rule | What was done |
|---|---|
| String used as a list | By type. A list function at `[Char]` is its `String` counterpart (`t5-names.tsv`, helpers in `lib/T5/String.fmn`), otherwise `String.toList` / `fromList` at the boundary; patterns go through `String.uncons`. `length` is `T5.String.length`: code points, not UTF-16 units. |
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

37 modules have neither (before: 15). Tables: `firmiana-tools/t5/survey/t5-preview*.tsv`.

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

`fmn_us_uncons` copies the rest of the string (`runtime/fmn_ustring.h:438`), so each of these takes time quadratic in the string's length. `t5`
notes 28; read in the source, 24 are real:

- **Whole texts (10), the ones that matter.** Seven are the same search, `breakOn`: `Firmiana/Mono/Concurrent.hs:140`, `ExternAsync.hs:214`, `Io.hs:132`,
  `Loop.hs:112`, `FfiBuilderCheck.hs:41`, `terminal/src/WasmYield.hs:79`, `WasmYieldO9.hs:35`. Also `replace` (`WasmReactor.hs:119`), `subst` over the
  vector template (`Firmiana/JsVector.hs:115`) and `fileValues` (`Firmiana/Mono/WebFile.hs:87`).
- **Literals, shaders, `elm.json` (4):** `Json/Encode.hs:111`, `AST/Utils/Shader.hs:74`, `Mono/Spec/Base.hs:247`, `Make.hs:681`.
- **Short strings (10):** names, one line or one condition: `AST/Constraints.hs:87`, `Derive.hs:157`, `Members.hs:65`, `Firmiana/JsEqCheck.hs:85`,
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
| R17 | A written `==` that compares all fields is dropped: Firmiana's `==` does that. |
| R18 | `*>` in a monad variable is one more argument. |
| R20 | `[n ..]` and `repeat x` get their length from the lists they go with. |
| none | A module without declarations gets `noDeclarations : ()`, because Firmiana wants at least one. |

**A record type with an `Ord` instance is now a constructor around a record** (R3 made it an alias): `ModuleName.Canonical`, `Pkg.Canonical`,
`Facts.UseFact`. Firmiana compares records by field name, Haskell by field order, so the order of maps, and with it the output, would have differed without an error.

Derived order is the same as Haskell's for `Bool`, `Ordering`, `Maybe`, `()` and constructors; not for `Result` (`Err` is the greater) and records. t5 reports
those (R17). `Bool`, `Order` and `()` cannot be keys in Firmiana: 8 hits.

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

`firmiana-tools/t5/check/issues/let-time/LetTime.fmn`, without any t5 output: a local definition that uses a custom type with `derive compare` as a `comparable`
makes the compiler (`elmficHead`) about 1.6 times slower for **every** local definition checked after it in the same `let`. 14 of them: 0.25 s;
17: 1.1 s; 19: 2.7 s. With `Int`: 0.04 s always.
Names decide which definitions are checked after it (shorter names first), so the count alone does not show it.

In the port this would stop the build: 26 functions, all in `Firmiana/Mono` and `Firmiana/JsElab` (`Known` 7, `Spec.*` 10, `Hoist*` 4, ...), each take more than 8 s
to check; some of their modules took minutes. `IterState.stateProgramWith` was reduced to this cause; that the others have the same one is assumed, not checked.
`check/assumed/held.py` lists them; in the assumed check they, and two functions that take the compiler's own String apart, count with their signature only.

# T5-IO: `IO` becomes `Task`, the persistent store, 12 Dec 2026

Branch `feat/t5-rules2` with ficus `e96a6a93` merged (T5-A1r, T5-A4, the harness). The rules are in `STYLE.md` section 8. This section
replaces the counts above. No rule needed a change of the Firmiana language.

## Rules

| Rule | What was done |
|---|---|
| R23 | `IO a` is `Task Error a` (`T5.IO`); `Error` is an `IOException` or an exit. `catch`, `try`, `handle` and `throwIO` go by the type of the exception (condition `exc:T` in the name table): `IOException`, `SomeException`, `ExitCode`; other types are UNMAPPED. |
| R23, kernel | `t5-io.tsv` is the one table: module, name, `Kernel.IO` name, Firmiana type. `t5 kernel-io` writes `Kernel.IO` with these types and no bodies, against which everything is type checked. |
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
  constructors and a derived `Ord` (`ManagerTable`, `Spec/Main`, `Spec/Phases`, `Spec/Resolve`; compared in `Facts`, `Modules`, `FirmianaTest/Find`).
- **`Type.Type`** has 91 places left, most from `StateT` over the store's monad. In Haskell a plain state of the store's monad would remove them.

# T5-K1: the text and byte kernels, and the first pilots that run, 12 Dec 2026

Branch `feat/t5-k1` from `073142bd` with T5-A2 (`f3ac32bb`) merged. No change of the language and none of the Haskell sources was needed.

`firmiana-tools/t5/kernel/`: 22 modules by hand and `t5_text.c` (FFI: compare, slices, search, formatting), 3,400 lines without the empty ones.
`AST.Prim.*`, `Data.Utf8`, `String`, `Bytes`, `Bytes.Cursor`, `Chomp`, `Keywords`, `Encode`, `Decode`, `Literals`, `Parse.Primitives`,
`Elm.String`, `Json.String`, `Kernel.ByteString`, `Builder`, `Keyword`, `Scientific`, and `T5.StateM` (`StateT` over the store's monad).

## Checks

`firmiana-tests/t5/pilots.py`, part of the gate step `t5`. The cases (`firmiana-tests/t5/kernels/*.hs`) are written once, in Haskell; t5 translates them
and all modules they use, and both programs must print the same lines. So the translation of each kernel call is tested as well.

- 247 lines, all equal. Kernels: empty, ASCII, 2 to 4 byte characters, invalid UTF-8, texts of 42 KB; `Chomp` over every character.
- **P-pure:** `Optimize.DecisionTree` on 5,000 random sets of patterns, its encoder and decoder, `Data.Bag`, `Index`, `NonEmptyList`, `OneOrMore`.
- **P-uf:** 6,000 random sessions and one large type through `Type.Instantiate`, `Unify`, `Occurs`, `UnionFind` and the readout of `Type.Type`.
- Nothing of the translated text was corrected by hand: each difference became a rule or a fix in a kernel.

`pilots.py --bench` (not a gate), at the larger size; Haskell `-O1`, Firmiana through `gcc -O2`; the start of the program is taken off. Machine not idle.

| Case | Size | Haskell s | Firmiana s | Firmiana / Haskell |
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

Four times the size takes four to eight times as long in Firmiana: no quadratic loop. In the small unify sessions 42% of the time is `fmn_free_slow` of the runtime.

## Rules

- Quasi quotes of `Literals`, `Keyword` and the name types; string literals at the name types, as values (`ascii`) and as patterns (through the constructors).
- `coerce` through newtypes; `==` of `ByteString` by `Kernel.ByteString.equal`; `StateT` over the store's monad by `T5.StateM`.
- **A fallback of `oneOfWithFallback` that has work to do** becomes a function (`oneOfElse`). In the loop `[... items (x : done)] (reverse done)` Haskell computes the
  reverse once; Firmiana made it at every item and the continuations kept it: 1.5 GB for 8,000 definitions. `chompCaseEnd` and `chompLetDefs` have this form.
  The same can be in any project function with an argument that it uses in one branch only; only a larger size shows it.

PENDING 14 -> 0, UNMAPPED 955 in all; 4,876 of 5,261 declarations are fully mapped and 3,865 compile with the real kernels.

## Differences that stay

- A `String` of the compiler holds valid UTF-8 only: invalid bytes are repaired where Haskell keeps them. The parser checks a file before it makes a name, so this should not be reachable (not proved).
- `toString` of `utf8-string` gives U+FFFD for U+FFFE and U+FFFF; `Kernel.ByteString.toString` does the same, `toText` does not.
- Top level values are computed at the start of a Firmiana program (0.8 s for the texts of the cases). A large table in the compiler costs its time in each run.

# T5-K2: the kernels for the system and for documents (12 December)

Its `Kernel.IO`, `Kernel.Doc` and `Builder.File` take the place of those in `check/stubs` (types only). The stubs of `Kernel.Builder`, `ByteString`, `Keyword` and
`Compiler.Bytes.*`, and `check/assumed/string_names.py`, have no use in `--all` any more.

# T5-A5: a build path without threads (12 December)

Branch `feat/t5-a5` from `feat/t5-a2` f3ac32bb. Cabal flag `sequential` (off):

    cabal build exe:fmn -fsequential --builddir=dist-newstyle/sequential

No CPP: the flag chooses `src/sequential` in place of `src/threaded`, which hold the same four modules with the same API. What
they share (`Context`, `ContextException`) is `src/utils/ThreadSafe/Context.hs`.

| Module | threaded (default) | sequential |
|---|---|---|
| `ThreadSafe.Fork` | a thread and an MVar | a deferred action, run at its first `await`; result or exception kept; `await` of a running one is a crash |
| `ThreadSafe.Cell` (`new`, `newEmpty`, `read`, `take`, `put`) | MVar | IORef; `read`/`take` of an empty cell and `put` into a full one crash |
| `ThreadSafe.Progress` (`Reporting`'s two tracked phases) | Chan, `forkIO`, `timeout` | each message printed when sent |
| `ThreadSafe.Writes` (`File.Writer`) | a thread per write, one lock per path | each write at once; the first failure raised at the end of `withWriter`; no locks |

For the port, the translator takes `src/sequential`. The awaits nest as deep as the longest import chain (GHC's stack grows;
Firmiana must have the stack for it). Package downloads and builds run one after the other.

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

16 `IORef`/`MVar` values. "Cell" = a kernel cell of Firmiana; "argument" = passed down instead.

| Value | Set / read | Proposal |
|---|---|---|
| `Flags.typedOutputRef` | once by the command / `Build`, `Details` | argument: a field of their `Env` |
| `Flags.extraSrcDirRef`, `overlayOnlyPkgsRef`, `corePackagesRef` | once / `Build`, `Details` (IO) | argument: the same record |
| `Flags.stuffSuffixRef` | once / `Root.getStuff` | argument of `getStuff` |
| `Flags.keepModulesRef` (and the value `firmianaChecks` read from it once) | once / pure code in `Canonicalize.Expression`, `.Pattern`, `Parse.String` | cell, written once before the first read: an argument would cross the parser and canonicaliser |
| `Firmiana.JsonMode.flag` | once / `Reporting`, `File.readBytes` | cell, written once |
| `Firmiana.Mono.Facts.registry`, `Modules.registry` | each typed module appends / `Make` takes all | cell (append), or argument: results of the build |
| `Details.surrogatesRef` | package threads / `badBuild` | argument: part of the module's failed result |
| `Firmiana.ParserCompat.added` | `Details` / `Build` | argument: part of `Details`, or cell |
| `Parse.ElmStrict.strictThreads`, `Parse.RangeSugar.firmianaThreads` (keyed by `ThreadId`) | around one parse / parsers | argument: a field of the parser state; no thread ids then. Safe in the sequential build: no await inside a parse |
| `Root.elmHomeWarned` | `Root` (one warning) | not needed if the warning is given once at start; else cell |
| `WebHtml.rerun` | `Make` | not needed: a return value of `Make` |
| `ThreadSafe.Writes.pathLocks` (was `File.pathLocks`) | threaded writes | not needed: not in the sequential build |

Besides these: about 40 `unsafePerformIO (lookupEnv "FIRMIANA_...")` switches, and two uses that are not globals
(`Type.Store.Mutable.run`, which the persistent store replaces; `Json.String.fromComment`).

## Out of scope: the dev server

`terminal/src/Develop*` (`fmn reactor`) needs `snap-server`, which serves each request on its own thread, and
`Develop.Socket` forks a reader thread beside a 5 s ping loop (`threadDelay`) per websocket. A Firmiana version needs an HTTP
server and a websocket kernel on an event loop, or `reactor` stays out of the self-hosted compiler. `worker/` (not built
by any step) got `../src/threaded` as a source directory.

## Threaded against sequential

- Typed corpus and type cases (`firmiana-tools/t5a4/compare.py identity`): 871 projects (193 rejected), 17,519 output files, texts
  and exit statuses: 0 differ.
- `firmiana-tools/t5a5/identity.py` (give both binaries the same file name): the examples (64, 5,762 files), 8 of them with their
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

`firmiana-tools/t5a4/compare.py time` on `corpus/pkgs-sample` and `corpus/apps`, one round (highest load 7.47), 12 December.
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

- Parser modes: `_modes` in the state of `Parse.Primitives` (`Modes`, one word: the Elm mode, `.fmn` syntax, `..` seen);
  `ElmStrict.withMode` and `RangeSugar.withFirmiana` set it, no `IORef`, no `ThreadId`. The hand-written kernels
  `Primitives.fmn`, `AST/Prim/Module.fmn` and `Kernel/Keyword.fmn` carry the field.
- Cells: a surrogate literal in a package is a `Status` of `Elm.Details`; the second run of `WebHtml` is a result of
  `Make`; `--dom-recover` is an argument down to `JsDomPatch` (no `setEnv`; the variable is still the default);
  `Flags.firmianaChecks` takes `()`. No other pure top level value read a cell.
- `Direction = Sub | Cmd` in place of `Bool` keys; `Int` keys in the three `sortOn` of a `Bool`.
- Endless lists and values that need themselves: `Derive`, `Type.Dump`, `KnownAlt`, `Print`, `LeafSplit.analyse`,
  `Spec.Base.Src` (`srcGroup`, `srcAllLocals`).
- Guards: `RowShape` `inner`, `Hoist` `ben` and `ev`.
- `Build.DocsGoal` is a record; `collectLambdas` returns `(a, b, cs)`.
- `Terminal.*` has no GADT or existential type (`Terminal.command`); `Terminal.app` takes the arguments.

`firmiana-tools/t5a7/cli.py` compares the help texts and argument errors of two binaries.

## Not done

- `Reporting`: `catch` at `IOException` and `ExitCode` only would change what an internal error prints (a corrupt
  `.elmi` ends in one).
- `Firmiana/ResolveTrace.hs`: the lines would have to travel through the results of compile and `Build` to `Make`, for a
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

The gate step `t5` failed since T5-A5 (`ThreadSafe.*` is in `src/threaded`, which `firmiana-tests/t5/kernels.py` did not
search); fixed here.

| | |
|---|---|
| `Kernel.IO` | Every action of `t5-io.tsv` (48), checked against the table's types. Streams and arguments are `Console` and `Cli`; the rest is `extern task` in `kernel/t5_io.c`. `FileSystem` is not used: its errors do not have the system's text. |
| `Builder.File`, `Builder.Firmiana.JsonMode` | `File` by hand: a background write is done at once and its failure waits for the end of `withWriter`, as in Haskell. |
| `Kernel.Doc`, `Kernel.Ansi` | ansi-wl-pprint 0.6.9, the part that the compiler uses. A group and `plain` are marks, not rewritten documents; a Doc is plain data. |
| Translator | Temporary files, handles and `withCreateProcess` with record updates (new kind `field` in `t5-io.tsv`); a total `case` over the constructors of `SimpleDoc` and the ANSI types. `NativeHarden` has nothing UNMAPPED. |

**Failures carry GHC's text**, measured for each operation: kind, the action's name, the system's text, path. `check/file` compares about 850 lines of output,
the exit codes and the files that are left: missing, unreadable, read-only, not UTF-8, names that are not ASCII, links and loops, a removed
current directory, `/dev/full` for writes of 0 to 100,000 bytes, processes (exit codes, signals, output on both streams at once), 64 MB files, and two Firmiana and two Haskell programs
at one lock. `check/doc`: 245,000 lines at 9 widths, with colors and plain. ASan and UBSan find nothing in `check/file`.

**Found:** `File.getTime` in Haskell makes the picoseconds a `Word32` before it divides, so the stored "nanoseconds" are not the file's. The cache files hold them, so
`Builder.File` does the same.

**No `Vector` in an `extern task`** (FFI rule): bytes cross as `Bytes`, with two pure externs that copy. So the port needs `elm/bytes`.

## Differences from Haskell that stay

- A name on disk that is not UTF-8 is read with U+FFFD (Haskell keeps the bytes). `getLine` drops a `\r` at the end.
- stderr writes flush stdout first. A closed pipe ends the program with 141, without a message.
- A builder that fails on a full disk names the action that opened the file, also when GHC would name a later write.
- Ctrl-C while a program that was started runs (`delegate_ctlc`) does not raise `UserInterrupt`.
- `renderPretty` with a ribbon other than 1 calculates with 64 bits; the compiler has 1 only.

## POSIX only, and not run elsewhere

`t5_io.c` compiles for Windows (llvm-mingw) and is written for macOS, but ran on Linux only. The file lock, starting a program, `canonicalizePath` and links, and the home
directory fail on Windows with "not written for Windows yet".

## Left for `make`

`MVar`, `Chan`, `forkIO`, `IORef` and `timeout` (stage A5); `GuiApp`'s and `GuiCmd`'s own foreign imports (`chmod`, `exec`); `hDuplicate` in `Run`.

# T5-rules3: what `make` to C still needs, 12 December 2026

Branch `feat/t5-rules3` from `feat/t5-k1` `91388105`, with `feat/t5-k2` `82803db6` merged. `check/standin` and `check/stubs` are gone: every check uses the
real kernels. `check/assumed/string_names.py` has no use any more.

**UNMAPPED 955 -> 874 (the kernels of T5-K2) -> 496. Needed for `make` to C: 435 -> 173, in 25 modules.** 5,079 of 5,261 declarations are fully mapped (before: 4,890).

`t5 preview` now says for each one whether `Make.run` reaches it (`T5.Reach`, from the HIE names: `c`, `make` for the other outputs, `other` for other commands);
`causes.py BEFORE AFTER` makes this table from `survey/t5-unmapped.tsv`. `Terminal.*` (16 GADT, the command line's own parser) counts as `other` because the reachability starts at `Make.run`,
but the program needs it for every command.

| class | cause | before | now | modules |
|---|---|---:|---:|---|
| rule | embedded files, values of the build | 104 | 0 | Firmiana.Mono.CRuntime, Firmiana.Mono.Overlay, Firmiana.Mono.Embed, Firmiana.CorePackages + 13 |
| rule | environment switches | 42 | 0 | Firmiana.Mono.Known, Firmiana.Mono.Borrow, Firmiana.Mono.Rc.Base, Firmiana.Mono.Inline + 14 |
| rule | Data.Graph, Data.Array, Data.Sequence | 40 | 0 | Graph, Firmiana.Mono.Unbox, Firmiana.Mono.Borrow, Firmiana.Mono.Spec.Expr + 5 |
| rule | other single names (unsafeChr, isControl, zipWithM_ ..) | 15 | 0 | Parse.String, Reporting.Error.OddChar, Type.Dump, Firmiana.Mono.RcCheck + 1 |
| rule | Identity | 14 | 0 | Firmiana.Mono.Known |
| rule | Text.Read | 12 | 0 | Firmiana.Mono.RowShape, Firmiana.Mono.Known, AST.Extern, Firmiana.Mono.ExternTask + 5 |
| rule | bits and showHex at Integer | 7 | 0 | Firmiana.Mono.CGen.CText, Reporting.Error.Syntax |
| rule | deriving Enum and Bounded, `[minBound ..]` | 5 | 0 | Firmiana.Mono.Sized |
| kernel | language-glsl, parsec | 24 | 24 | Parse.Shader |
| kernel | http-client | 16 | 0 | Reporting.Exit, Deps.Registry, Deps.Solver, Elm.Details |
| kernel | SHA-256 | 2 | 0 | NativeFfi |
| kernel | edit-distance | 2 | 0 | Reporting.Suggest |
| T5-A5 | MVar, Chan, forkIO, timeout | 77 | 77 | Build, Reporting, Elm.Details, Elm.ModuleName + 2 |
| Haskell | global cells (IORef, ThreadId) | 45 | 45 | Parse.RangeSugar, Parse.ElmStrict, Firmiana.Mono.Facts, Firmiana.Mono.Modules + 3 |
| Haskell | Bool in keys, compared Bools | 10 | 10 | Firmiana.Mono.ManagerTable, Firmiana.Mono.Spec.Phases, Firmiana.Mono.Facts, Firmiana.Mono.Modules + 2 |
| Haskell | infinite lists, values that need themselves | 8 | 6 | AST.Optimized, Canonicalize.Derive, Canonicalize.Expression, Firmiana.Mono.KnownAlt + 4 |
| Haskell | exceptions at SomeException | 6 | 6 | Reporting |
| Haskell | GADT | 3 | 3 | Build |
| Haskell | trace file written by pure code | 2 | 1 | Firmiana.ResolveTrace |
| Haskell | refutable `a : b : cs =` | 1 | 1 | Elm.Compiler.Type |
| not for C | other commands (repl, reactor, publish, test ..) | 294 | 222 | Develop, Repl, Parse.Keyword_TH, Data.NonEmptyMap + 22 |
| not for C | other outputs (JS, HTML, WASM, GUI) | 145 | 101 | Http, Generate.JavaScript.Expression, WasmReactor, WebHtml + 14 |
| | **all** | **874** | **496** | |
| | **needed for C** | **435** | **173** | |

## Rules

| Rule | What was done |
|---|---|
| R13 | `$(embedFiles ..)` and `embedFilesMt` are values of one generated module `Embedded` (`T5.Embedded`; the choice ST or MT is the compiler's own `mtSelect`). Also there: the version of `elm.cabal`, and `Firmiana.BuildInfo` from the variables `FIRMIANA_BUILD_COMMIT` and `FIRMIANA_BUILD_DATE` when t5 runs, else "unknown". Modules that are only Template Haskell helpers are set aside. |
| R13 | `unsafePerformIO` of `lookupEnv` is a value (`Kernel.Environment`). Not for `FIRMIANA_DOM_RECOVER`, which the program sets itself: Firmiana computes top level values at the start. |
| R20 | `[minBound ..]`, `iterate f x !! n`. A local value that needs itself only in the rest of a `do` block of a function-like monad is a function of `()`. |
| R3 | A selector of a record with several constructors is a `case`, with Haskell's fault for the others. |
| R7 | A value that only a join function (the fall through of guards) needs moves into it. Without this `Unbox.checkCounted` walked each branch twice at each level. |
| tables | `Data.Graph`, `Data.Array`, `Data.Sequence`, `Text.Read` at numbers, `Identity`, bits of `Integer`, categories of characters, edit distance, SHA-256, and the types of http-client that modules other than `Http` use. |

`firmiana-tests/t5/kernels/KernelLibrary.hs` has cases for all of them, written once and run in both languages (gate step `t5`), with the embedded texts by length and SHA-256.

**Found in the compiler** (`elmficHead`): two `case` on known constructors in one expression, with the same variable name and records of different types, give C that gcc refuses:
"conflicting types for `v_r`". `check/issues/same-name/Main.elm`, plain Elm, is the program.

## Slice T5-A7: changes in the Haskell sources (place and proposal; nothing is changed)

| Hits | Place | Proposal |
|---:|---|---|
| 45 | `Parse/RangeSugar.hs:48-68,104`, `Parse/ElmStrict.hs:34-54`, `Firmiana/Mono/Facts.hs:72-85`, `Firmiana/Mono/Modules.hs:67-79`, `Elm/Details.hs:721-739`, `Firmiana/ParserCompat.hs:24-46`, `Root.hs:372-382` | Global cells, not changed by T5-A5, which lists a proposal for each: the two parser modes as an argument or a field of the parser's state (no thread numbers without threads), the registries as results of the compile step |
| 8 | `ManagerTable.hs:66,104,106`, `Spec/Main.hs:74`, `Spec/Phases.hs:118,119`, `Spec/Resolve.hs:301` (the type: `Spec/Base.hs:125`) | `Bool` in keys: a type `Direction = Sub \| Cmd deriving (Eq, Ord)` in this order |
| 2 | `Facts.hs:86`, `Modules.hs:80` (and `FirmianaTest/Find.hs:67`) | `sortOn (not project, name)`: `(fromEnum (not project), name)` |
| 4 | `Canonicalize/Derive.hs:221`, `Type/Dump.hs:557` | the first free name of an endless list: a loop `firstFree n` |
| | `KnownAlt.hs:273`, `Print.hs:69` | `[0 ..]` as an argument: `refill` with a counter in place of the list; `take (length ..)` |
| 2 | `LeafSplit.hs:179` (`rs`), `Spec/Expr.hs:389` (`locals'`) | values that need themselves: `rs` by a fold from the left for `before` and one from the right for `later`; `locals'` by a function that builds the `Src` when it is looked up |
| 6 | `Reporting.hs:455-464` | `fromException` at `SomeException`: `catch` at `IOException` and at `ExitCode` only, in the sequential version |
| 3 | `Build.hs:1002-1004` | GADT `DocsGoal a`: a record with the function `finish :: .. -> IO a`, one value for each constructor |
| 1 | `Firmiana/ResolveTrace.hs:44` | a file written by pure code: collect the lines in the result and write them in `Make` |
| 1 | `Elm/Compiler/Type.hs:70` | `a:b:cs =` : `collectLambdas` returns `(a, b, cs)` |
| (16) | `Terminal/Internal.hs`, `Terminal/Error.hs` | GADT of the command line: plain types, as above |
| (1) | `Make.hs:153`, `Firmiana/JsDomPatch.hs:79` | `FIRMIANA_DOM_RECOVER` as an argument in place of `setEnv` (JS only) |

Still a kernel: `Parse/Shader.hs` (24), the GLSL parser; a parser of the declarations only would accept shaders that language-glsl refuses, so this is a decision. `Http` is needed when a package is not in the cache.

## Lazy arguments

`survey/t5-lazy.tsv` (`T5.Lazy`, written by `t5 preview`) lists what Firmiana computes and Haskell only on some paths, after R7 and the rules have moved what they can:

| needed for C | calls / values | of these |
|---|---:|---|
| an argument with work, for a parameter that some paths do not use | 245 | 151 parameters; 6 with a partial function in it |
| a `let` with work that some paths do not use | 339 | 14 with a partial function, 4 with recursion |

One path without a use is enough to be listed, also when that is the error path or a condition inside a `filter`, so many of these cost nothing. The partial functions are mostly `!!`; I read most of these places, and
there the index is checked or valid by construction: no reachable crash found. The 4 recursions follow the expression or type and end. The 10 worst, by reading, not measured:

| Place | Computed always in Firmiana |
|---|---|
| `RowShape.hs:59` `inner` | all types below each type application, through the cycles: the time can be exponential. Haskell only for an argument `#i` |
| `Hoist.hs:213` `ben`, `ev` | two analyses of the whole program in each round; only the last round needs them |
| `LeafSplit.hs:157` `rb`, `rr` | all branches, also when the first has decided |
| `Known.hs:812` `bodies`, `fam`, `memoKey` | the family of the function at each call |
| `Known.hs:910` `bodies`, `fam`, `dyn` | the same at each specialization |
| `Known.hs:329` `rw env` (also `KnownAlt.hs:143`, `Known.hs:1045`) | a new map at each binder |
| `Type/Solve.hs:108` `newEnv`, `typed`, `mrValues` | maps at each `let` of the program |
| `Unbox.hs:627` `wrapperUses` | a walk over the program for statistics that are off |
| `CGen/Program.hs:71` `lazyOut` | the whole output joined and searched |
| `WrapperMain.hs:80` `follow args` | all arguments rewritten at each step |

**Proposed rule R28.** (1) A parameter in the table gets the type `() -> a`, its callers pass `\_ -> argument`, and the function begins with `let x = xLater ()`, which R7 moves into the branches: computed at most once, where it is used.
(2) Where the use is inside a local function or a lambda that can run several times, `Lazy a` of the overlay module `Lazy` in place of `() -> a`, for parameters and for `let`: it is Haskell's meaning exactly, for one cell.
(3) Only where the analysis says so and the argument has work; a function that is passed as a value keeps a wrapper with its old type. For `RowShape` and `Hoist` a guard in the Haskell source is simpler.

# T5-rules4: laziness, cells, the command line, 12 December 2026

Branch `feat/t5-rules3`. **UNMAPPED 496 -> 421. Needed for `make` to C: 173 -> 121, in 23 modules**, although the command line now counts (+17); 24 more are in a kernel that refuses for now.

| class | cause | before | now | modules |
|---|---|---:|---:|---|
| kernel | language-glsl, parsec | 24 | 0 | Parse.Shader |
| T5-A5 | MVar, Chan, forkIO, timeout | 77 | 77 | Build, Reporting, Elm.Details, Elm.ModuleName + 2 |
| Haskell | global cells (IORef, ThreadId) | 45 | 0 | Parse.RangeSugar, Parse.ElmStrict, Firmiana.Mono.Facts, Firmiana.Mono.Modules + 3 |
| Haskell | Bool in keys, compared Bools | 10 | 10 | Firmiana.Mono.ManagerTable, Firmiana.Mono.Spec.Phases, Firmiana.Mono.Facts, Firmiana.Mono.Modules + 2 |
| Haskell | infinite lists, values that need themselves | 6 | 6 | Canonicalize.Derive, Firmiana.Mono.KnownAlt, Firmiana.Mono.LeafSplit, Firmiana.Mono.Print + 2 |
| Haskell | exceptions at SomeException | 6 | 6 | Reporting |
| Haskell | GADT | 3 | 19 | Build |
| Haskell | refutable `a : b : cs =` | 1 | 1 | Elm.Compiler.Type |
| Haskell | trace file written by pure code | 1 | 1 | Firmiana.ResolveTrace |
| Haskell | the command line replaced (withArgs) | 0 | 1 |  |
| later | kernel that refuses for now (GLSL) | 0 | 24 |  |
| not for C | other commands (repl, reactor, publish, test ..) | 222 | 205 | Develop, Repl, Data.NonEmptyMap, Http + 11 |
| not for C | other outputs (JS, HTML, WASM, GUI) | 101 | 95 | Http, Generate.JavaScript.Expression, WebHtml, GuiApp + 2 |
| | **all** | **496** | **421** | |
| | **needed for C** | **173** | **121** | |

Of the 121, 77 wait for T5-A5 (no threads), and the other 44 for T5-A7.

## Rules

| Rule | What |
|---|---|
| R28 | What Haskell computes only where it is used (`T5.Delay`, from the places that `T5.Lazy` finds). See below. |
| R24 | `IORef` is the kernel `Kernel.IORef`: new, read, write, modify, atomicModify. A cell of the whole run (`unsafePerformIO (newIORef x)`) is a top level value. A top level value that only reads a cell (`unsafePerformIO (readIORef c)`) becomes a function of `()`. |
| R24 | `ThreadId` is an `Int` and `myThreadId` is 0: there is one thread. |
| kernel | `Parse.Shader` refuses `[glsl\| \|]` with "GLSL blocks are not supported yet by this build of the compiler, which is written in Firmiana. Use the Haskell build for this program." The preview counts its 24 places as `later`, not as UNMAPPED. A full parser comes after the fixed point. |

## Cells

Firmiana has no operation that replaces a value for good, and an `extern` function cannot take a value of any type. So the compiler has one new kernel, `overwrite : Lazy a -> a -> Bool`: the cell is the overlay's `Lazy`, whose value it replaces
(`compiler/src/Firmiana/Mono/Cell.hs`, `runtime/fmn_cell.h`). It is known only inside a project module with the name `Kernel.IORef`, there is no overlay module for it, and it is for C only. The runtime text is added only where a cell is used: the C of 24 programs (the targets, and those of `firmiana-tests/lazy1`) is byte for byte that of `elmficHead`.

**Top level values that read a cell**: Firmiana computes them at the start, before the command line is read. `t5 preview` follows what runs then (calls with all their arguments, and functions given by name) and writes `survey/t5-cells.tsv`.

| Value | Cell | Now |
|---|---|---|
| `Firmiana.Flags.firmianaChecks` (`Firmiana/Flags.hs`) | written by `Make` from the flags; read in `Canonicalize/Expression.hs:87`, `Canonicalize/Pattern.hs:113`, `Parse/String.hs:351`, `Elm/Details.hs:731` | a function of `()` |

There is no other one. T5-A7 could make it an argument in Haskell too.

## R28: what is computed only where it is used

A parameter that some paths do not use, or such a `let`, is delayed when

- (a) what it holds may crash (a partial function such as `!!` or `head`, also one call deeper) or calls the function that it is in, always; or
- (b) its work can grow with the input: a recursive or unknown function, a fold, map or walk, of something with a variable in it.

Constructors, fields, arithmetic and lookups in a map stay strict, and so does an expression without a variable. What would compute a delayed value is delayed too.
The type is `() -> a` when no path uses it twice, and else `Lazy a`, which computes at most once. A function that is passed as a value, or that gets too few arguments, is wrapped in one with its old type.

| needed for C | places | `() -> a` | `Lazy a` | strict | of the strict: little or constant work | accumulator | needed by something strict | only inside a function |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| arguments | 245 | 90 | 77 | 78 | 38 | 38 | 0 | 2 |
| `let` | 339 | 73 | 175 | 91 | 35 | 0 | 56 | 0 |
| **all** | **584** | **163** | **252** | **169** | 73 | 38 | 56 | 2 |

Of the 24 places that may crash or call themselves again, 22 are delayed. `survey/t5-lazy.tsv` has the verdict for each place.

Strict for other reasons than little work:

- **The accumulator of a loop** (38): `go (n - 1) (f acc)`. Each round would put a function around the last one, and the first use would need a stack as deep as the loop was long. Where what goes in may crash, it is delayed all the same.
- **Needed by something strict** (56): an accumulator, or a value that is put in a constructor, a tuple or a list, or a tuple that a `case` takes apart (`case (a, b) of`). Two of them can crash, only inside a function that they call: `rced` (`Make.hs:441`) and `workers` (`Unbox.hs`). Both are the ordinary result of their pass.
- A function that Firmiana written by hand calls keeps its type (`T5.Hand`); only `Store.ok` is concerned.

**What is still computed and Haskell does not compute:**

- What a constructor field, a tuple or a list element holds, when that is built. `T5.Lazy` does not look at those.
- What only a function uses that may never run (a step of an action, the function given to `List.map`): 530 places for C with work that can grow. Nearly every step of an action is such a function, so this counts as used.
  Where the value may crash or calls itself again it is delayed here too: 35 of 47; of the other 12, 6 go to `Store.ok`, which hand written Firmiana calls, and 6 are needed by something strict.
- The argument of a function that was passed as a value: its wrapper has the old type.

`RowShape.hs:59` and `Hoist.hs:213` are covered by the same rule, without a case of their own. The Haskell source is not changed; their guard is in T5-A7.

`firmiana-tests/t5/kernels/KernelLazy.hs` (gate step `t5`) has the cases, in Haskell and Firmiana, each with the number of times that a counted function ran: an argument that would crash, one that would not end, one used twice (computed once),
functions with such parameters as values, in records and with too few arguments, the same for `let`, a loop of 100,000 rounds with an accumulator, and cells.

## Checks

`check.py --all` with the compiler of this branch: 0 failed; among it all modules in three ways (the subset, with the kernels, and 5,018 of 5,121 fully mapped declarations with the rest assumed). Gate step `t5`: all equal.
The refusal of `[glsl|` was run once by hand, in a small program; no check has it.

## More for slice T5-A7

| Hits | Place | Proposal |
|---:|---|---|
| 16 | `Terminal/Internal.hs:24-93`, `Terminal/Error.hs:33-47` | GADT of the command line (already in the table above): plain types, now needed for C |
| 1 | `terminal/src/Main.hs:49` | `withArgs ours (commands ..)`: give the arguments to `Terminal.app` |
| (2) | `Terminal/Helpers.hs:45,117` | `unsafePerformIO` around a parser, for `bump` and `install` only: run it in `IO` |
| | `RowShape.hs:59`, `Hoist.hs:213` | the guard, as decided |

The 45 places of the global cells need no change any more.

**Found**: `"\u{FFFF}"` gave the pair D800 DBFF in place of Elm's D7FF DFFF since T5-A2 (a signed `quotRem`), in C and JS. `integ/dec12b` has the correction (`d15d7494`), and it is taken over here. The checks of T5-rules3 did not see it because they ran with `bin/elmficHead`,
which does not have T5-A2. From now on they need a compiler of this branch, for the cells.

**Not done**: the merge of `integ/dec12b` and `src/sequential` in place of `src/threaded`, because `feat/t5-a5` (`cff2fdfd`) does not contain `integ/dec12b` yet.


# T5-rules5

Branch `feat/t5-rules3`, on T5-rules4 (`ff6f7104`).

## 1. The cell is closed

`Firmiana.Mono.Cell` knows `Kernel.IORef` only when `FIRMIANA_SELFHOST=1` is in the environment (any other value is off). `firmiana-tools/t5/check/kernels.py` sets it, and every check that compiles the kernels
uses that module. Without it a module `Kernel.IORef` with a constructor `FmnCell` is ordinary code: its own function bodies are used, in C as in JavaScript. The variable is read when the program is
specialized, after the cached objects, so switching it needs no clean build.

**What keeps a read of a cell on its side of a write:**

1. `Kernel.IORef` reads and writes only inside the function of a `Task` step, each at most once, and what is written or returned comes from what was read. The scheduler starts a step after the one before it
   has returned. No pass moves an expression out of a function.
2. Inside one function the passes put only variables and literals in another place. Every other argument is bound by a `let` where it stood, in its order (`Inline.instantiate`), and stays when it is not used (`MSeq`).
   No pass looks for equal expressions, so two reads are not merged. `Hoist` moves only tests of a vector's count.
3. One rule does postpone or drop an expression: (T) of `Inline`, and `ListFuse`, for what is quiet (`Firmiana.Mono.Quiet`). **This was a gap**: `lazyValue` of a *global* cell counted as quiet. No wrong program was seen,
   because of 1, but nothing in the compiler forbade it. The read is now a kernel of its own (`current`), and neither kernel is ever quiet, nor is a function that calls one.
4. For the C compiler it is an ordinary load and store of the same memory.

The order of two `let`s is not such a guarantee (the front end sorts them by dependency), and `Kernel.IORef` does not rely on it.

`firmiana-tests/t5/selfhost.py` (gate step `t5`): a user's `Kernel.IORef` without the variable, with `0`, with `1`, and as JavaScript; and 11 sequences of reads and writes against the same steps in Haskell, with a 12th for `peek` in a tuple that is matched
(read, write, read; a read that is not used; one action run again after a write; two cells swapped; a loop; pairs, lists and functions in a cell; a cell in a cell; a read that one branch uses), with `--rc` at `-O0`, `-O2`, `-O3`,
with `--no-rc`, and with the Inline and Known passes off.

## 2. Without threads: `src/sequential`

`feat/t5-a5` (`ba29d08f`, which contains `integ/dec12b` `0344df2c`) is merged. t5 reads `src/sequential` and never `src/threaded`; its HIE files come from a build with `+persistent-types +sequential`.
`ThreadSafe.Fork` is no kernel any more: `Cell`, `Fork`, `Progress` and `Writes` are translated like any other module (a fork is a value that runs at its first `await`).

**UNMAPPED 421 -> 352. Needed for `make` to C: 121 -> 55, in 23 modules**; 24 more are in the kernel that refuses for now.

| class | cause | before | now | modules |
|---|---|---:|---:|---|
| T5-A5 | MVar, Chan, forkIO, timeout | 74 | 0 | Build, Reporting, Elm.Details, Generate |
| Haskell | GADT | 19 | 19 | Terminal.Internal, Terminal.Error, Build |
| Haskell | Bool in keys, compared Bools | 10 | 10 | Firmiana.Mono.ManagerTable, Firmiana.Mono.Spec.Phases, Firmiana.Mono.Facts, Firmiana.Mono.Modules + 2 |
| Haskell | exceptions at SomeException | 7 | 7 | Reporting |
| Haskell | infinite lists, values that need themselves | 6 | 6 | Canonicalize.Derive, Firmiana.Mono.KnownAlt, Firmiana.Mono.LeafSplit, Firmiana.Mono.Print + 2 |
| Haskell | context of a fork: class Context, ContextException | 2 | 10 | Elm.ModuleName, Elm.Package |
| Haskell | refutable `a : b : cs =` | 1 | 1 | Elm.Compiler.Type |
| Haskell | the command line replaced (withArgs) | 1 | 1 | Main |
| Haskell | trace file written by pure code | 1 | 1 | Firmiana.ResolveTrace |
| later | kernel that refuses for now (GLSL) | 24 | 24 | Parse.Shader |
| not for C | other commands (repl, reactor, publish, test ..) | 205 | 202 | Develop, Repl, Data.NonEmptyMap, Http + 8 |
| not for C | other outputs (JS, HTML, WASM, GUI) | 95 | 95 | Http, Generate.JavaScript.Expression, GuiApp, WebHtml + 2 |
| | **all** | **421** | **352** | |
| | **needed for C** | **121** | **55** | |

Not complete, needed for C (23): Terminal.Internal 10, Reporting 7, ThreadSafe.Context 6, Terminal.Error 6, Firmiana.Mono.ManagerTable 4, Build 3, Firmiana.Mono.Spec.Phases 2, ThreadSafe.Fork 2, Canonicalize.Derive 1, Elm.Compiler.Type 1, Elm.ModuleName 1, Elm.Package 1, Firmiana.Mono.Facts 1, Firmiana.Mono.KnownAlt 1, Firmiana.Mono.LeafSplit 1, Firmiana.Mono.Modules 1, Firmiana.Mono.Print 1, Firmiana.Mono.Spec.Expr 1, Firmiana.Mono.Spec.Main 1, Firmiana.Mono.Spec.Resolve 1, Firmiana.ResolveTrace 1, Type.Dump 1, Main 1

Nothing waits for T5-A5 any more. All 55 are T5-A7. New on its list, from this merge:

| Hits | Place | Proposal |
|---:|---|---|
| 10 | `src/utils/ThreadSafe/Context.hs`, `ThreadSafe/Fork.hs:79,85`, the instances in `Elm/ModuleName.hs:56` and `Elm/Package.hs:216` | `fork` and `forkWithKey` take the text of the context (`String`) in place of `Context k =>`, and the class goes. `ContextException` becomes a constructor of the one error type that R23 needs |
| 1 | `Reporting.hs:110` | `attemptWithStyle` catches every exception: the same decision as `reportExceptionsNicely` (R23) |

Two small rules: `unsafePerformIO (do { v <- lookupEnv ..; return (case v of ..) })` with a `case` or `if` (`MtSelect.forced`), and `sequence` at a Traversable type of the project (`Build.findRoots`).

t5 now refuses a HIE file that was made from another version of its source. Until now it took types from the old one, and the assumed check failed with type errors far from the cause.

`growPools` grows in place since the merge, and `check/store` uses it so. `survey/t5-cells.tsv` is unchanged: `Firmiana.Flags.firmianaChecks` is still the only top level value that reads a cell.

## 3. What is left of laziness

### The two strict values: `rced` and `workers`

Both hold a partial function or a recursion, and both stay strict.

- `rced` (`terminal/src/Make.hs`, `if rcMode then .. else Right program`). Without `rcMode` it is `Right program`: no work. With `rcMode`, `counted = rced >>= ..`, and `case unboxChecked of` takes `counted` apart on every path. Between the definition and that `case` there are only `lookupEnv` calls and lines on stderr. So Haskell computes it whenever Firmiana does; only the order of a crash and a statistics line could differ.
- `workers` (`Firmiana.Mono.Unbox.unboxProgram`, from `analyse`) cannot fail and ends. The only partial functions below `analyse` are two `maximum (0 : ..)`. Its loop gives `new` only clones that were not refused before, so `refused` grows in every round, and there are finitely many clones. Haskell computes it on nearly every path as well. The exception is `FIRMIANA_S2_NO_UNBOX=1 FIRMIANA_UNBOX_STATS=1` with `--no-rc`, where nothing prints the statistics: there Firmiana does unneeded work, with the same output.

### What constructors, lists and functions as values get

Firmiana computes a field, an element and the argument of an unknown function at once; Haskell does so when they are used. R28 cannot delay them, as the type of the field would change. `T5.Held` lists each one that holds a partial
function ("may crash"), a call of a function with one ("inside") or a recursion: `survey/t5-held.tsv`. Needed for C:

| holds | field | record | tuple | list element | function value | library call |
|---|---:|---:|---:|---:|---:|---:|
| a partial function | 76 | 32 | 29 | 20 | 3 | 139 |
| a function with one inside | 52 | 67 | 60 | 36 | 12 | 307 |
| a recursion on a part of what was taken apart | 134 | 44 | 63 | 104 | 1 | 122 |
| another recursion | 33 | 12 | 18 | 41 | 1 | 131 |

Two questions: can such a value fail where Haskell does not look at it, and can it run for ever?

**Run for ever: one place, refused now.** `Generate.JavaScript.Builder.makeLevel` makes the indentation levels without end (`Level tabs (makeLevel (n + 1) tabs)`). t5 had translated it, and the translated compiler would have
hung on every JavaScript output. `T5.Endless` finds such functions: every path calls the function, or its cycle, again at once, and Haskell would finish it (`spin n = spin (n + 1)` is not refused: R28 delays what calls it). They are now UNMAPPED (R20, "calls itself on every path"); for T5-A7: take the depth, `Level Int`, and
make the tabs from it. It is not needed for C, and **no function needed for C is endless**. Fixture: `check/refused`. The other 105 recursions end: they go down an expression, a pattern or a type by `children` or `dealias`, a list that
gets shorter (`ClosureChain.chunks`), or branches with one test less (`toDecisionTree`).

**Fail: none.** The partial functions by guard:

| Partial function | Why it cannot fail, used or not |
|---|---|
| `maximum` | always `maximum (0 : ..)` or of a list that starts with an element |
| `minimum` (`Type.Dump`) | behind a match on the empty list, or of `d : ds` |
| `xs !! i` | `i` comes from `zip [0 ..]` over the same list, or stands behind `i < length xs` |
| `head`, `last`, `init` | in a branch of a match that excludes the empty list, or of `x : xs`; `D.commaSep` gets no empty list from any caller |
| `Map.require`, `Map.!` | the key comes from the table itself, or from an import, export or jump target that an earlier phase has checked; Haskell fails for a missing one as well |
| array `!` (`Graph`) | vertices of the graph that the array was made with |
| `crash` in `pickPath`, `needsTests`, `Version.compiler` | only for a state that is a compiler bug in Haskell too |
| inside `bindDefs`, `listFuseStats`, `twinProgram`, `analyse`, `fieldRead` and 45 others | the same, one call further down |

**Test.** `held/HeldPlugin` makes GHC compute these values at once in the Haskell compiler, so a place that the table gets wrong shows as a crash, a loop or another output (`held/test.sh`: 18 cases of its own; the endless
`makeLevel` was found by it). It leaves alone what t5 refuses with R20. What it computes at once: arguments of constructors, tuples, list cells and unknown functions, of `pure` and `return`, the elements that `map`, `fmap`,
`<$>` and `zipWith` make at lists, `Maybe`, `Either` and pairs, and the values of `Data.Map`.

| Compared with the ordinary compiler | Programs | Files | Crash, loop or other output |
|---|---:|---:|---:|
| `held/compare.py`: all programs of `firmiana-tests`, `reactor`, `targets` and `ElmFiccusSamples` to C, every fourth also to C without counts, JavaScript and types | 1,563 | 2,736 outputs | 0 |
| `t5a4/compare.py identity`: `corpus/pkgs-sample`, `corpus/apps`, `tests/types/cases` (193 rejected, with the whole text of the errors) | 871 | 17,519 | 0 |

The order of some messages differs (packages while they are downloaded; errors of files with the same time, which Elm sorts by time), and differs in the same way between two runs of the ordinary compiler.

What this does not show: programs that take a path none of these takes, and the modules of other commands (`repl`, `publish`, ..).

## 4. Pilot P-result

`Reporting.Result`, `Canonicalize.Pattern` and `Canonicalize.Type`: translated by t5, compiled by Firmiana and compared with Haskell (`firmiana-tests/t5/presult.py`). The program reads and parses each module of the typed corpus, makes its
environment from real interface files, and canonicalizes every pattern and every type in it seven times: as it is, and changed in six ways that give errors (arguments too few, too many or of another kind, one name for all variables, unknown constructors and types,
tuples of five, integers over 64 bits, record constructors, `()` as a type argument). It prints every result and the whole text of every report.

**Result on the whole corpus: 584 projects, 4,325 modules, 10,941,813 lines, 912,120 errors, 0 differing** (the two outputs are the same 629 MB).

| Error | Reports |
|---|---:|
| NAMING ERROR | 365,007 |
| TOO MANY ARGS | 295,878 |
| TOO FEW ARGS | 155,237 |
| NAME CLASH | 51,421 |
| BAD PATTERN | 24,719 |
| BAD TUPLE | 15,169 |
| INTEGER TOO LARGE | 3,597 |
| BAD RECORD EXTENSION | 1,039 |
| BAD IMPORT (from the environment) | 3 |

Not compared: 10 modules with shaders (t5 refuses the GLSL parser until the fixed point); 334 that import a module without an interface (a package that changed since its release, a module that nothing exposed reaches, tests); 12 that neither program parses, as
the checks of `.fmn` are on; for 5 the environment itself has errors, and those are compared. The gate step `t5` runs 14 of the projects, with every error above but BAD IMPORT.

### For the rate checkpoint

| | |
|---|---|
| Haskell lines | 472 (132 + 170 + 170), 34 declarations, all translated |
| New rules | 0 |
| New kernels | 0 |
| Corrections by hand | 0 |
| Differences found in the translation | 0 |
| Work | no time on the three modules themselves. The harness (769 lines) took about 1.5 hours of elapsed time, beside item 3; it was not timed separately |
| Waits for T5-A7 | none of the three |

Two errors were in the harness: `Paths_elm` was among the translated modules, and a version range `a <= v <= b` was not understood.

Time and memory, whole corpus, CPU seconds (Haskell GHC -O1; Firmiana through C, gcc -O2). "Reading" is everything before the canonicalizer: interfaces, parser, environment. A round is one pass over all patterns and types, without printing.

| | Haskell | Firmiana | Ratio |
|---|---:|---:|---:|
| Reading and one round, valid input | 5.2 s, 88 MB | 20.3 s, 68 MB | 3.9 |
| One more round, valid input | 0.14 s | 0.60 s | 4.2 |
| One more round, all seven ways | 1.2 s | 8.0 s | 6.7 |
| The whole run with all text printed | 138 s, 468 MB | 166 s, 303 MB | 1.2 |

Why slower: no function stands out in the profile. About 40% of the time is allocating and freeing (`fmn_free_slow` 33%, `fmn_alloc` 8%): each step of the `Result` monad makes a few closures that live for a moment, which GHC
mostly removes by inlining `>>=` with its continuations. With errors the ratio is higher because an error holds the list of possible names: Haskell makes it when the report is printed, Firmiana at once. When everything is printed, both make it.

# P-parser: the parser, translated, against Haskell, 12 December 2026

Branch `feat/t5-pparser` (`integ/dec12c` + `feat/t5-rules3` 4b3d0923). Harness: `firmiana-tests/t5/pparser.py`, `pparser_deep.py`, `pparser/*.hs`.

## 1. UNMAPPED with T5-A7 in

353 -> 320 in all; needed for C 55 -> 23, in 10 modules; PENDING 0. Another 24 are in `Parse.Shader`, refused until T5-K3.

| Module | Count | What |
|---|---:|---|
| Reporting | 7 | `reportExceptionsNicely`, `attemptWithStyle`: exceptions at `SomeException` (R23), R9 |
| ThreadSafe.Context, ThreadSafe.Fork, Elm.ModuleName, Elm.Package | 10 | the class `Context` and `ContextException` |
| Firmiana.Mono.ManagerTable | 2 | `Bool` in a key (R17) |
| Firmiana.Mono.Facts, Firmiana.Mono.Modules | 2 | `takeAll`: `fromEnum` at `Bool` (R14), brought in by T5-A7 |
| Firmiana.Mono.CGen.Base | 1 | `declare`: an endless range; not in the table before |
| Firmiana.ResolveTrace | 1 | `unsafePerformIO` |

`Generate.JavaScript.Builder.makeLevel` is gone: a `Level` is a depth, and the tabs are made from it. The JavaScript is the same, byte for byte, as that of `elmficINTEG10` (gates `jsid`, `jsc-identity`, the applications, and a module nested 156 levels deep).

## 2. The translation

19 of the 22 files in `Parse/` are translated (4,300 lines). The others: `Parse.Primitives` (807 lines) is the kernel of T5-K1, by hand, and runs in every case here; `Parse.Shader` is refused; `Keyword_TH` is only for GHC.

| For the rate checkpoint | |
|---|---|
| Haskell lines | 4,300 translated, 807 by hand before (T5-K1) |
| New rules, new kernels, corrections by hand | 0, 0, 0 |
| Differences found in the translation | 1 (a surrogate as a `Char`, below) |
| Work | none on the modules. The harness (885 lines) and the measurements: 2 h 40 min elapsed, of which most was waiting for runs |

## 3. The comparison

Each module of the typed corpus (9,861 `.elm`) and 1,686 `.fmn` files and type cases, as it is (in three modes) and changed in 28 ways: cut off, characters deleted, swapped or inserted, indentation, tabs, invalid UTF-8, numbers, escapes,
missing tokens. Compared: the whole tree of an unchanged module, a checksum of the tree of a changed one, the title, region and whole text of every error. 24 modules with shaders are left out.

| | Trees | Errors | Titles | Lines | Differing | Known |
|---|---:|---:|---:|---:|---:|---:|
| Checks for C | 186,268 | 302,072 | 94 | 5,590,941 | 0 | |
| Checks for JavaScript | 188,062 | 300,278 | 94 | 5,587,094 | 0 | 858 lines |

**The known difference** (gone since T5-src2, below). `'\u{D800}'`, for JavaScript only: Elm accepts it and keeps 0xD800; a Firmiana `Char` cannot hold a surrogate and gets U+FFFD. A build to C refuses the literal in both. To be equal for JavaScript the code in
`Src.Chr` has to be a number or text. Not decided.

The gate step `t5` runs 60 files of each kind with 56 changes each, for C and for JavaScript.

## 4. Stack

The least C stack that works (`ulimit -s`, main thread) against the least `-K` of GHC, KB. `python3 firmiana-tests/t5/pparser.py --compiler FIRMIANA --files 2 --deep` prints all 190 rows.

| Input | Haskell | Firmiana |
|---|---:|---:|
| 12,800 nested types | 13,012 | 21 |
| 12,800 nested tuples | 11,520 | 21 |
| `::` chain of 40,000 | 10,622 | 21 |
| list of 40,000 | 4,714 | 25 |
| 32,000 imports | 3,847 | 25 |
| 8,000 definitions | 965 | 52 |
| `CAVS512.elm`, 5 MB | 1,511 | 25 |
| 3,200 nested patterns, cut off (the error is reported) | 1,777 | 1,392 |

Parsing needs no C stack that grows: what is still to do after a step is in `Task` cells, so the `loop` combinator of the T5-A6 survey is not needed for the parser in C. Reporting an error deep inside a nest recurses, about 0.4 KB for
each level, and is nearly always below GHC.

**An experiment:** the parser modules use only `ok`, `chain` and `map` of `IO`. With these as plain functions (no `Task`) the output is the same, the time 5% less, and the stack grows: 112 MB for the `::` chain, 61 MB for the types, 7 MB for 8,000
definitions. So `Task` stays.

## 5. Time and memory

CPU seconds, the whole corpus (126 MB), parsing alone; Haskell `-O1`, C `gcc -O2`.

| | Haskell | Firmiana | Ratio |
|---|---:|---:|---:|
| Reading the files | 0.57 s | 0.35 s | |
| One more round, parsed | 2.5 s | 36.7 s | 14.8 |
| One more round, parsed and every node visited | 2.8 s | 38.1 s | 13.6 |
| Most memory (174 MB or more of it is the text) | 587 MB | 336 MB | 0.6 |

Why slower: `callgrind` gives half of the instructions to `fmn_free_slow` and 5 to 7% to `fmn_alloc`. At least 12 cells are made and freed for each byte of source: `oneOf`, `specialize` and `inContext` get lists of alternatives and closures that are built when
the parser runs, used once and dropped. GHC lifts those that do not depend on an argument and inlines the others. To try: lift constant parsers and lists out of functions, and test the next byte before
the list of alternatives is built. At this speed the compiler's own sources (3.5 MB in Haskell) would parse in about 1 s.
Why slower: measured in [PERF-CPS-NOTE.md](PERF-CPS-NOTE.md). Of the 20.3 s, 12 s are the parser (its `Task` steps, and one-constructor types that are heap objects). The closures of the `Result` monad, named here at first, are
only a fifth of the canonicalizer's instructions. With errors the ratio is higher because an error holds the list of possible names: Haskell makes it when the report is printed, Firmiana at once.

# T5-src2: the last changes of the Haskell source before the whole compiler is translated, 13 December 2026

Branch `feat/t5-src2` from `feat/t5-pparser` 05f0c011; compiler `elmficSRC2b` (`elmficSRC2` without the fix of `OkFloat` below). **Needed for C: UNMAPPED 23 -> 0, PENDING 0.** 336 of the 352 modules that are not by hand are fully mapped (5,345 of 5,424 declarations).
Left: `make` to the other outputs 63 (95 before), other commands 202, `Parse.Shader` 24 (until T5-K3).

## 1. The 23 declarations

| Place | Change |
|---|---|
| `ThreadSafe.Fork`, the class `Context` (4 instances) | no class: `fork` and `forkWithKey` get the text, or the function that makes it (`Module.toContext`, `Pkg.toChars`) |
| `ThreadSafe.Context` | by hand in the port: `recrashWith`, and what `Reporting` asks (`isInterrupt`, `isExit`). `T5.IO.Error` has a third constructor, `InContext` |
| `Reporting` | no exception classes; `throwIO` in place of `throw` |
| `Firmiana.ResolveTrace` | by hand in the port (`t5_trace` in `t5_text.c`); `emit lines value` gives the value, as t5 drops the first argument of `seq` |
| `Mono.CGen.Base.declare` | a loop in place of an endless list |
| `Mono.Facts`, `Mono.Modules`, `Mono.ManagerTable` | 0 or 1 in the key in place of a `Bool` |
| `Crash` | on the kernel list, but the module was not there. Now `recover`, `crash_` |

**Found by the pilot:** `Parse.NumberUnderscore.OkFloat` held the text of a float with underscores (`1e1_0`, `.fmn` only) as a thunk that reads the source buffer
by address. The pilot program printed the tree after the buffer was gone and got NUL bytes and garbage: 1 case in 5.6 million lines. The compiler uses
the literal while the buffer lives, and its output was right (a module with 240 such floats, JavaScript and C, before and after: the same). The field is strict now.

**What an internal error prints.** The text is the same. GHC's backtrace below it has two other lines, because of `throwIO`:
`toExceptionWithBacktrace, called at .../GHC/Internal/IO.hs:260:11` and `throwIO, called at builder/src/Reporting.hs:443:36` (before `.../Exception.hs:89:42` and `throw, called at builder/src/Reporting.hs:447:42`).
In the port a crash of the compiler itself ends the program at once, as before: it has neither a backtrace nor the context of the fork.

## 2. Possible names

`PossibleNames` holds a function of `()` that gives both tables: the type, `notFound`, the two `toPossibleNames`. The texts are the same.

## 3. Characters

`Chr` and `PChr` (source, canonical, optimized, `IsChr` of the decision tree, the literals of the pattern check) hold the number of the code point. `Bytes.Encode.codePoint` and `Bytes.Decode.codePoint` write and read it, so `.elmo` files do not change.
The text of a literal in JavaScript is the new module `Generate.JavaScript.CharLiteral`, plain builders, which also took 32 places off the list for JavaScript. A module with every surrogate class as expression and pattern gives Elm's JavaScript, dev and `--optimize`.
In the port a surrogate has its three bytes again. Cases: `KernelCodes.hs` (every code point, and the context of a fork), and more surrogates in the changes of `pparser.py`. Build to C: refused as before.

## 4. Against `elmficPPARSE1`

| | |
|---|---|
| `t5a4/compare.py identity` (`elmficSRC2` and `elmficSRC2b`) | 871 projects (193 rejected), 17,519 files, 0 differ |
| `t5a5/identity.py` cold package builds, error cases | 806 files, 0 differ; 16 cases, only the backtrace above |
| compile time (`elmficSRC2`), one round, corpus (highest load 6.31) | user instructions 3,095.3 -> 3,095.6 x 10^9 (+0.01 %), CPU 904.7 -> 902.2 s |
| P-parser, whole corpus | 11,547 files, C 185,452 trees and 302,889 errors, JavaScript 188,976 and 299,365, 0 differ, no known difference |
| gates | `t5`, `check.py --all` (5,345 of 5,345 fully mapped declarations compile), `jsid` 24 + 4 listed, `jsc-identity` all identical (also against `elmficPPARSE1`: 28 + 7, the same bytes) |
| P-result, whole corpus | 584 projects, 4,323 modules, 911,080 errors, 0 differ |

## 5. What is missing to build the whole translated compiler for C

`t5 translate all` with `lib/` and `kernel/`: no module is missing any more. What `Make.run` reaches through modules that C output itself does not need still holds it back:

| Missing | What | Holds back |
|---|---|---|
| `Http` | a kernel: 18 declarations over http-client, TLS, zip-archive. For a first build one that refuses is enough when the packages are in the cache; of what `make` reaches, `Elm.Details`, `Deps.Solver`, `Deps.Registry`, `Deps.Website` and `Reporting.Exit` use it | `Elm.Details.load`, so all of `Make` |
| `Firmiana.JsDomPatch.domRecover` | `FIRMIANA_DOM_RECOVER`, which the program sets itself: an argument | `Generate.JavaScript`, `Wasm` |
| `Elm.Compiler.Type.Extract.extractTransitive` | append at a tuple | `Generate.JavaScript` (debug metadata) |
| `WebHtml.gzip` | zlib | the gzip page |
| `GuiApp.chmod` | `CMode`, a foreign import; `Kernel.IO` has a chmod | `.gui` output |
| `Main` | a main with `make` (and `init`) only: `repl`, `reactor`, `publish`, `install`, `bump`, `diff`, `test`, `run`, `gui` have 202 unmapped places. `Terminal.Helpers` (2) is for `install` and `diff` | the program |

| Lines of Firmiana | Modules | Lines |
|---|---:|---:|
| Translated, reached from `Make` and `Terminal` | 326 | 113,400 |
| `Embedded` (runtime, overlay and core packages as texts, 4.4 MB) | 1 | 108,600 |
| By hand (`lib/`, `kernel/`) | 60 | 12,300 |

Not known before the first build: the time and memory to compile it (the largest program so far is the parser pilot, 9.6 MB of C), and the size of one C file for gcc.



# T5-E1: the whole translated compiler as a native executable, 13 December 2026

Session 1 of at most 3 (decided: if the whole translated compiler does not work after three sessions, back to building it by
module groups). Branch feat/t5-e1 from feat/t5-src2 6ac3411c. Scripts: `firmiana-tests/t5/e1build.py` (translate, C, gcc, each
under MemoryMax=10G, results in WORK/e1build.json) and `firmiana-tests/t5/e1smoke.py` (suite C, test1 runner C, init, help texts,
timing).

## 1. The gaps of T5-src2

| Gap | Now |
|---|---|
| `Http` (18 declarations) | `kernel/Builder/Http.fmn` by hand: every request fails with `BadHttp url (OtherException "This build of the compiler has no HTTP: the packages must be in the cache already.")`; `toUrl` encodes as Network.HTTP does |
| `WebHtml.gzip` | `terminal/src/Gzip.hs` alone; by hand `kernel/Terminal/Gzip.fmn` + `kernel/t5_zlib.c`: deflateInit2(level 9, window 15+16, memLevel 8, default strategy), as the zlib package's `bestCompression`. **Platform dependency: the system libz (`-lz`)** |
| `GuiApp.chmod` | `terminal/src/Chmod.hs` alone (`FilePath -> Int -> IO ()`); by hand `Kernel.IO.setMode` |
| `JsDomPatch.domRecover` | t5 no longer forces FIRMIANA_DOM_RECOVER (setHere removed: T5-A7 made it an argument) |
| `Type.Extract.extractTransitive` | R12: `mappend`/`<>` at a pair is the pair of the appends (fixture line in check/rules/Lists.hs) |
| a main with make and init | `terminal/src/Commands.hs` (intro, outro, init, make out of Main), `terminal/src/SelfMain.hs`; t5 treats SelfMain as a Main (InIO.programMain, Names.topName) |

## 2. What the first builds found

Translator (t5):
- Printer: `a <| b |> c` lost its parentheses (Elm INFIX PROBLEM); a mixed chain now gets them, `side` checks the associativity.
- Embedded names held `fmn_` (e.g. `runtime_fmn_bx_live_h`): CGen's substring tests read them as runtime uses (Browser.Events
  refusal). Embedded names now drop `fmn_`.
- `eagerOk`: a let-bound `given` default (etaTo) counted as harmless and was evaluated eagerly; its `Lazy.lazyValue` read an
  empty cell of the sequential build on every path. Fixture lines in check/rules/Lists.hs and Monads.hs.
- A Haskell String-as-list scan (`c : rest -> ... go rest`) becomes `String.uncons`, which copies the rest: quadratic. On the
  runtime texts and the generated C this made `make` of a suite program 6.5 s and of the test1 runner 1077 s. New module
  `Firmiana.TextScan` (splitOn, replaceAll, breakOnce), a hand kernel in t5 over String.split/String.replace, now used by
  Data.List.Utils.breakOn (all `replaceOnce` of the scheduler patches), MtSched.replaceOnce, WebFile.fileValues and the
  JsVector template (results equal: runghc check on every kind). Some 50 other translated functions still scan with uncons;
  all seen run on short strings (names, lines).

Compiler (both are in elmficHead too):
- CGen chooses runtime pieces and refuses programs by substring tests over the generated C, so a string literal holding
  `fmn_http_send(` (the compiler's own C text) was a use: "HTTP WITHOUT A BROWSER". `Firmiana.Mono.CGen.LiteralGuard`: a literal's
  C text never holds `fmn_`/`FMN_` (split into adjacent C strings, same bytes).
- Unbox rule 2 rebuilt `Just r` (r a record taken out of the boxed slot of `Maybe a`) from one leaf and `fmn_nul0`: a segfault.
  `Firmiana.Mono.UnboxBoxedField` leaves such a case site alone. Test firmiana-tests/unboxfield (10 checks; 3 fail on elmficSRC2b).

Compilers: elmficE1A (LiteralGuard), E1B (+ Unbox fix), E1C (LiteralGuard as a loop), E1D (+ TextScan); suite C of each =
elmficSRC2b.

## 3. Build (b5: elmficE1D, firmianaE1N5)

| Step | CPU | Peak | Result |
|---|---:|---:|---|
| t5 translate (5324 declarations, 353 modules) | 31 s | 2.0 GB | |
| C (`elmficE1D make`) | 211 s | 9.8 GB | one file, 82.4 MB, 1,961,900 lines; texts are static data already (3.4 MB of literals) |
| gcc -O1, one file | 172 s | 5.3 GB | executable 26.6 MB |
| gcc -O0 -fno-inline -g1 | 59 s | 3.7 GB | for stack samples |

No split and no lower level needed. The C step's peak (9.8-10.0 GB over five builds) is at the 10G cap: before session 2,
try `+RTS -M8g` or a smaller `-A` for it.

## 4. Smoke test (firmianaE1N5 against elmficSRC2b)

- `make` of the 13 suite programs and of the test1 runner (`fmn test --seed 42 --fuzz 25` of firmiana-tests/test1): C byte for
  byte equal. `init`: files, text and exit code equal. `make --help`, an unknown command and an unknown flag: equal.
- `--help` and no arguments differ as expected: only make and init are listed, and the build stamp is `unknown, unknown`.

Time (CPU, median of 3; peak memory):

| | native | Haskell |
|---|---:|---:|
| dx0-like (init, counter to HTML, Hello to C), cold | 1.40 s, 59 MB | 1.27 s, 599 MB |
| the same, warm | 0.92 s | 0.75 s |
| test1 runner, cold | 15.96 s, 185 MB | 3.57 s, 1249 MB |
| test1 runner, warm | 16.45 s | 3.52 s |

The rest of test1's time is spread over the Mono passes (exprRefs, quietExpr, captures, Map lookups): no single hot spot in
33 samples.

## 5. T5-E2 (13 December 2026): memory, speed, corpora, EXPECT

Builds: elmficE1E (merge of origin/ficus 9ee9cd5c), E1F, E1G, E1H; translated firmianaE1N6 (from E1G), firmianaE1N7 (from E1H).

**C step memory.** The 82 MB translation peaked at 9.8 GB (E1D). Causes: (a) `CGen.Program.generateFor` kept thunks (`lazyOut`,
`pkUsed`, `extra`) that held the whole line list `gOut` alive after the text was built; they are now forced before the result
(`seq`), output unchanged. (b) The copying GC doubles the live heap: `+RTS -xn -A16m -M8g` (non-moving old generation) is the recipe
now written into `e1build.py`. `-M6g` overflows. Peaks: E1E `-M8g` alone 8.7 GB; E1F default RTS 8.9 GB; E1G `-xn -A16m` 7.6 GB;
translated build via e1build 7.4 GB (E1G) / 7.8 GB (E1H). The margin under 8 GB is small.

**C step time.** 211 s CPU to 125 s CPU. Fixed points that re-read every body every round were replaced: `Firmiana.Mono.Fixed.shrinkTo`
(worklist greatest fixed point: `Inline.quietClones`, `ListFuse.calmClones`), `Free.captures` (bodies read once, only clones whose
callees changed are re-run; `locals` accumulates instead of building Map unions), `Inline.sizeAtMost` (stops at the limit),
`Ir.exprRefs` (one list from the right). C text identical for the same input.

**Speed of the native compiler** (test1 runner, CPU, cold): N5 16.0 s, N6 12.4 s, N7 9.7 s against Haskell 3.4 s (2.85x, target 2x
not reached). dx0-like: N5 1.40 s, N7 1.37 s cold / 0.90 s warm against 1.20 / 0.72 s. Memory 185 MB against 1249 MB.
Flat profile of N5 (perf -F 499, `firmiana-tests/t5` scratch `perfmod.py` maps `fNNN_name` symbols to the `/* cNNN module.name */`
comments): fmn_free_slow 16.2% (runtime), Mono.Ir.children 6.1, List.foldrHelper 5.6, Mono.Quiet.quietExpr 4.0, List lambda@125 2.8,
Dict.get 2.4, fmn_alloc 2.4, Mono.Ir.exprRefs 2.4, fmn_cmp 2.35, Set.member 2.1, fmn_ap1 2.0, List.any 2.0, fmn_ap2 1.9,
Mono.Free.grow 1.8, Mono.Inline tinyCopy lambda 1.65. By module: List 20.8, runtime free 16.2, Dict 11.7, Mono.Ir 10, Quiet 4.5,
Free 3.9, Set 2.5. N7: fmn_free_slow 18.3, Dict 20.3 (balance, insertHelp, get), List 14.9, Mono.Ir 7.4, Free 2.9, ListFuse 2.6.
Remaining cause: `Known` (iterCase ~662, iterInlineOnce ~697 with finalPlan, up to 16 rounds) recomputes `captures` over
the whole program after every reduction (about 20 call sites in all), and builds Dict maps per call. Next: an incremental or cached
`captures`; PGO / -O2 for the gcc step (not tried); `fmn_free_slow` is cache-miss bound on child refcounts.

**Kernel added by hand.** `Builder.Firmiana.CacheStamp` (the merge of CACHE-4 added `Firmiana.CacheStamp`, which uses unmapped
ByteString/unsafePerformIO/UTCTime show calls) and `File.writeWith` / `writeWith_` in the Builder.File kernel; `isKernel` lists it.

**T5-EXPECT pilot.** Sidecars in `firmiana-tools/t5/expect/<Module/Path>.expect` (`{-# EXPECT bool-expr #-}`, may span lines), appended by
`t5 translate --expect DIR` (module `T5.Expect`) as exported `expectCases : List ( String, Bool )`. Pilot: Compiler.Data.List.Utils (29),
Compiler.Data.Index (12), Compiler.Elm.Version (11). `expect_haskell.py` runs them on the Haskell sources (all hold);
`expect_run.py` runs the translated modules with a compiler (all 52 hold, elmficE1G). Open: the harvest tool, in-source pragmas
after the fixed point.

**Small items.** `--help` of the native build ends with "This build of the compiler has the commands init and make only"; the stamp
comes from `FIRMIANA_BUILD_COMMIT` / `FIRMIANA_BUILD_DATE` set by e1build (`fmn 0.1.0-dev (8b2bfae8, 2026-12-13)`). firmianaE1N1-N3 deleted.

**Corpora** (`firmiana-tests/t5/e1corpus.py`: firmianaE1N7 against elmficHead; applications `make ENTRY --output=x.c`, packages `make EXPOSED --output=x.js`, and `init`; `ElmFiccusSamples`, `corpus/apps`, `corpus/pkgs-sample`; per-worker copies of elm-home-difftest; CPU new 351 s, ref 218 s). `init`: SAME. 587 runs over 583 projects: 567 BOTH_REJECT_SAME, 4 SAME, 16 DIFF_TEXT, no DIFF_EXIT, no crash, no timeout. The 16:
- 6 GLSL: 3 `[glsl|` blocks (Zinggi/elm-2d-game, dividat/elm-3d-scene, ryan-haskell/elm-3d) and 3 packages that depend on one (justgook/webgl-playground, nateabele/elm-3d-playground, robvandenbogaard/elm-compurob-explorations): the native build refuses GLSL on purpose (kernel Parse.Shader, decision above).
- 8 network: the reference downloads a missing package (and prints CORRUPT PACKAGE DATA / PROBLEM DOWNLOADING / INCOMPATIBLE DEPENDENCIES for it), the native build has the refusing Http kernel and prints TROUBLE VERIFYING DEPENDENCIES. Same exit code 1. Needs the Http kernel (FFI) to close.
- 2 progress line: adamstuller/elm-spa-composition and ilyakooo0/airlock: the reference prints `  ● toastal/either 3.6.4` before the same NO MAIN report. ilyakooo0 is SAME with fresh homes (an order effect of the shared worker home); adamstuller still differs with fresh homes (3.6.4 is not in the cache; unexplained, open).
No difference in an accepted program, since only 4 of 587 are accepted (the rest need the network or are not compilable): the corpora hardly test the type checker here. The typed corpus (`typed_check.py`, with elm-stuff caches) is the better test and was not run in this session.

## 6. Open for session 3

Speed (2.85x on test1, target 2x): an incremental `captures` for Known; PGO or -O2. The typed corpus and the types matrix with the
native build. The Http kernel (8 corpus differences) and GLSL. The two `●` lines. The EXPECT harvest tool and in-source pragmas.
The C step has little margin under 8 GB (7.4-7.8 GB).

## T5-E3 (session 3 of 3: speed, typed corpus, downloads)

Merged origin/ficus 00aceb58 (INTEG-12). INTEG-13 (dec13c, RegistryFile) was not on origin/ficus yet; merge it and give `Firmiana.RegistryFile` a hand kernel like CacheStamp when it arrives.

**Speed** (test1 runner cold compile, `perf stat -e instructions:u`):

| build | instr | CPU |
|---|---|---|
| Haskell E1H (before merge) | 25.51 G | 3.5 s |
| Haskell E1M (after) | 25.67 G | 3.5 s |
| native N7 (before) | 79.6 G | 10.0-10.4 s |
| native N8 (merge only, LiftFloat fixpoint) | 153 G | 22-26 s |
| native N9 (+Reach) | 74.6 G | 8.6 s |
| native N10 (+CapsOf) | 60.7 G | 7.7-7.95 s |

Ratio native/Haskell 3.1x -> 2.36x; target 2x not reached. New modules: `Firmiana.Mono.CapsInc` (incremental captures in Known, FIRMIANA_CAPS_FULL=1 / FIRMIANA_CAPS_CHECK=1 for the old path and a checked mode), `Firmiana.Mono.Reach` (work-list reachBack, LiftFloat/LiftConst), `Firmiana.Mono.CapsOf` (captures of only the clones ListFuse.mkEnv needs). The Haskell C output is unchanged (116 compiles compared, 0 differ). CapsInc does not help the test1 runner (no Iter reductions); it helps Iter programs.

Profile of the native test1 compile (eu-stack sampling, perf call graphs are not permitted here): ListFuse.mkEnv about 46% inclusive (Fixed.shrinkTo 36%, of which Inline.quietClones 29%, calmClones 7%). Flat: Dict operations 23%, fmn_free_slow 17%, core List 15%, Mono.Ir.children etc 7%, Rc.Top/Borrow.ownCtx 8%. Next three: (1) mkEnv quiet/calm/shrinkTo, (2) Dict ops with alloc/free, (3) Rc.Top/Borrow.ownCtx plus children list allocation. Gap: constructor fields and list elements are strict in the translation (T5.Lazy does not look at them). Untried: gcc -O2, PGO.

**Downloads**: the native Http kernel now uses system libcurl and zlib (`firmiana-tools/t5/kernel/t5_http.c`, linked with -lcurl): redirects, gzip, SHA-1 check against the registry hash, zip check and extraction as the reference. Connection-failure texts are libcurl's. `publish` upload is still refused. 10 network projects: 10 BOTH_REJECT_SAME, 0 differences. adamstuller: the reference updates the registry over HTTP (toastal/either 3.6.4 is newer than the cached registry); the old native build could not, so never saw 3.6.4. e1corpus now assigns jobs statically per worker so shared-home order is deterministic.

**Typed corpus** (typed_check.py, native N10, 581 projects): 562 SAME, 19 BOTH_REJECT_SAME. Against the Haskell build (`e1corpus.py --types`): 13 reject identically (the network ones plus salix-aws-spec etc), 6 differ in exit code: GLSL `[glsl|` projects (Zinggi, justgook, dividat, nateabele, ryan-haskell, robvandenbogaard), where the native build refuses on purpose (kernel Parse.Shader). No other difference.


# T5-FP: the fixed point of the self-hosted compiler, 14 December 2026

feat/t5-e1 after the merge of ficus 74d0911a (a7bba32b). Script: `firmiana-tests/t5/fixedpoint.py` (translate, C1 by the Haskell
compiler, N1 = gcc C1; C2 by N1, N2 = gcc C2; C3 by N2; then N2 against N1 with `e1smoke.py`). Before it: the compiler, its
HIE files and `t5` built from the same sources (`firmiana-tools/t5/README.md`).

**The fixed point holds**: C1 = C2 = C3 byte for byte, nothing cut or ignored (sha256 97e108f2a4dc0ef9... at c843b39b,
67,926,391 bytes; the hash changes with every commit, whose stamp is in the translated source). N1 and N2 are the same
executable, and give the same C on the 13 suite programs and the test1 runner.

| Step | CPU | Peak memory |
|---|---:|---:|
| t5 translate | 30 s | 2.0 GB |
| stage 1: C by elmficFP2 (+RTS -xn -A16m -M8g) | 109 s | 6.4 GB |
| stage 1: gcc -O1 | 138 s | 6.0 GB |
| stage 2: C by N1 | 174 s | 1.3 GB |
| stage 2: gcc -O1 | 139 s | 6.0 GB |
| stage 3: C by N2 | 174 s | 1.3 GB |

N takes 1.6x the CPU of the Haskell compiler on its own sources (target 2x) and 2.4 s on the test1 runner (Haskell 3.4 s;
firmianaE1N10: 7.8 s).

## Differences found and fixed

No stage differed in its C once it finished. Two things kept stage 2 from finishing or made it far too slow:

1. **Memory (compiler).** N1 passed 10 GB in C generation: `Spec.Base.unescape` recursed over a String character by
   character, which the translation does with `String.uncons` (each rest is a copy, and the recursion keeps them all); the
   `Embedded` module has very long literals. Now `Firmiana.Mono.Unescape`, which walks the pieces between the backslashes, one
   source for both compilers (equal to the old function on 2,000,000 random texts). The same memory and time are not seen in the
   test programs, whose literals are short.
2. **Time (translator).** Stage 2 took 6,091 s: a delayed value in a partial application (`mapM (fuseDef env) clones`) was
   counted as used once, so it became a `() -> a` thunk that every application computed again: `ListFuse.mkEnv`, a walk of the
   whole program, at each definition. `T5.Delay` now gives such a value a shared `Lazy` cell (about 50 places more).

New modules since T5-E3 (INTEG-13): `Firmiana.RegistryFile` has a hand kernel (`kernel/Builder/Firmiana/RegistryFile.fmn`);
`Canonicalize.Environment.AddLocals` and `Spec.DestructShared` translate as they are.

## Open

20 `NOTE R15` recursions over `String.uncons` are left (`t5-report.txt`), among them `AST.Derive.splitOn`,
`CGen.CText.condText`'s `balanced` and `Json.Encode.escape`. They are quadratic in the length of one text and are harmless on
what the compiler's own build gives them; a program with a very long one could meet them. A rule in t5 that walks a list of
the characters once would remove the class.

## Schedule (proposal)

Nightly after the post job, report only (it does not block a push): build the compiler with HIE files and t5, then
`fixedpoint.py`; about 20 minutes, 6.4 GB at most. It fails early when a new Haskell module needs a kernel or a translator
rule. Not a gate until it has run a week without surprises.


# PERF-t5a: compile time of the self-hosted compiler, 14 December 2026

Branch perf/t5a from a7bba32b, fast-forwarded to feat/t5-e1 cdb280d6 (with T5-FP). `make` of the test1 runner, cold,
`firmiana-tests/t5/perfmeasure.py` (instructions:u; CPU times moved with the load of the night queue):

| build | test1 instr | against Haskell | dx0 cold / warm instr |
|---|---:|---:|---:|
| Haskell elmficFP2 | 25.68 G | 1 | 3.64 / 2.30 G |
| firmianaE1N10 (T5-E3, before RT-inline) | 60.71 G | 2.36 | 15.26 / 9.89 G |
| firmianaE1N11 (T5-FP) | 26.77 G | 1.04 | 13.67 / 9.05 G |
| Haskell elmficT5PA1 | 25.41 G | 1 | 3.64 / 2.30 G |
| firmianaE1N12 (PERF-t5a) | 24.32 G | 0.96 | 13.67 / 9.05 G |

- **mkEnv** was slow because of the translator (a delayed value in a partial application computed `env` at every definition),
  fixed by T5-FP. In N11 `ListFuse.mkEnv` is 0.3% inclusive; no worklist was written.
- **Inline table** (`Firmiana.Mono.InlineScope`): `inlineDef` filtered the whole table for every definition. Haskell returns the
  same tree when all is kept, the translation builds it anew: `inlineStats` 8.7% -> 3.1% inclusive. C equal to elmficFP2
  (suite, examples, e1p, effects, effects2: 230 compiles; test1 runner; init).
- **dx0, T5-E2 to T5-E3** (1.37 -> 1.51 s): the instructions of dx0 fell (N7 15.65 G, N10 15.26 G). What did grow: `init` asks
  the registry over HTTP (24 -> 37 ms) and every process loads libcurl and what it needs (5 -> 21 shared libraries, about 3 ms
  each). The rest of the difference did not show again: N11, with the same libraries, is not slower than N7 in interleaved runs.
  Not changed.

**Stacks.** `perf` may not record call chains here (SELinux). `firmiana-tests/t5/stacksample.py` with
`firmiana-tools/t5/perf/sample.c` preloaded takes about 800 stacks per second of compile and names them from the C file.

**Left** (inclusive, they overlap; N12):

1. The persistent type store, 27% of test1 and 62% of Hello to C (native 8.67 G against 2.21 G on the warm compile, the
   reason for dx0's 3.75x). Its monad makes a closure per step and its `IntMap`s are red-black trees. It was the second of
   the two large users of Dict and is not changed: the way out that docs/T5-TRANSLATOR-DESIGN.md names, a kernel module over
   mutable cells for the Firmiana build, is a change of design.
2. Allocation and freeing (`fmn_free_slow` 18%). One part is general: the compiled `Dict.get` consumes its dictionary, so every
   node passed costs a dup and a drop. A borrowing `get` would be a change of the compiler's ownership inference and of the C
   of every program.
3. `CGen.Program.generateFor` 17% (with `Borrow` 10%).


## INTEG-14 (15 December 2026)

Branch `integ/dec15`: T5a, GATES-R4b, DESTRUCT-poly, R2c-small and WIN-B merged on ficus cdb280d6. The translation leaves out what cdb280d6
leaves out (182 UNMAPPED, 75 declarations left out, in both). Five places needed another form in the Haskell source, no translator rule:

- `DestructPoly.withParts`: an update of a record with several constructors; `PCtor` is rebuilt by position.
- `Spec.Expr` (instances of a let pattern's names): `takeWhileAntitone` and `dropWhileAntitone` on `sClones`. `splitLookup` copies the whole map
  in `T5.Map`, so `Spec.Keys.requestClone` now notes the keys in `sHeldKeys`, and they are looked up.
- `GuiApp`: `BS.all` (now `BS.span`).
- `Win64`: `readCreateProcessWithExitCode` with a working directory. The manifest's text is now inside the `.rc`, the object is the same.

C step (stage 1): over 10 GB after the merge, from `LiftBytes.heldSize` (R2c-small), which unfolded the functions in the body of a value that
is read, recursive ones too, 50 deep. Only builders are unfolded now: 6.7 GB, 100 s CPU, 69.1 MB of C (cdb280d6: 6.4 GB, 109 s, 67.9 MB).
Case `liftconst/L14ValueRead`. Stages 2 and 3 were not run here: gate step `fixedpoint`.
