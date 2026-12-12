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
| Tuples of 4 or more | `( a, ( b, ( c, d ) ) )` in types, patterns and expressions. |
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
