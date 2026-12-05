# Debug.toString on C and WASM (packages request 12)

Design note only. Base: ficus b1ea0315 (`bin/elmficHb1ea0315`), compared with `bin/elm0193` under node 21.5.

## What works today

`Debug.toString` and `Debug.log` already use option (a): `elm/core:Debug.toString` is a root of the `Printed` mark
(`Ficus.Mono.Marks.printedRoots`); the mark keys every type variable that reaches it by its exact type, and
`CGen.Expr` emits `showStmt` at that type, with one `fic_show_N` helper per type (`CGen.Helpers`).

Repro A (all equal to Elm byte for byte, on C and WASM): records (Elm's field order), custom types with negative
and nested arguments, `Dict`, `Set`, `Array`, tuples, `()`, `Result`, functions (`<function>`), String escapes
(`\"`, `\n`, `\t`, `\\`, `\r`, emoji, a raw U+0007 as Elm), Char escapes, Floats (`-0` as `0`, `1e+21`, `1e-7`,
`Infinity`, `NaN`). Also through `show : a -> String`, point-free `pointFree = Debug.toString`,
`List.map Debug.toString`, and values with free variables (`([], Nothing, Dict.empty)`, a phantom type).

The only accepted differences are the ones already decided: linear-algebra vectors and `toRecord` field order (rev 406)
and `Dom.getElement` field order (rev 383 g).

## What fails

The sweep's group 1 is not `Debug.toString` at all. elm-review depends on `elm-explorations/test`, which may use
kernel code and defines (`Test/Internal.elm:86`):

```elm
toString : a -> String
toString =
    Elm.Kernel.Debug.toString
```

`Expect.equal`, `Expect.ok`, `Expect.within`, the Dict/List diffs and fuzz reports call it. Repro B:

```elm
Debug.log "f" (Test.Runner.getFailureReason (Expect.equal { a = 1, b = "x" } { a = 2, b = "y" }))
```

C and WASM: `the kernel function Elm.Kernel.Debug.toString ... is not supported yet at 86:5-86:30`. Cause:
`Spec.Expr` refuses a bare `Can.VarKernel` outside VirtualDom/Browser, and `Type.Dump` records no use for a
`VarKernel`, so the `Printed` mark never reaches `Test.Internal.toString`'s variable.

Repro C (behind it): running any test (`Test.Runner.fromTest` then `r.run ()`) stops at
`Elm.Kernel.Test.runThunk` (`Test/Runner.elm:151`). `Test.Html` also uses `Elm.Kernel.HtmlAsJson.*` (not tried).
elm-review's supplement blocker (row variable in `Review.Rule.fromModuleRuleSchema`) is separate.

## Options

**(a) Static printer per type at each use with a known type (current).** Code: measured on C/WASM (gzip -9):
`Debug.toString 7` adds 0.1 KB / 0.35 KB gz; one list of a two-constructor type holding a record, `Maybe Char` and
a Float adds 9 KB native, 17 KB WASM, 5.6 KB gz, most of it the shared runtime (float printing, string escapes,
list/container code); each further type is one small helper (repro A: 21 helpers, 332 C lines for about 20 types).
Only programs that print pay. RC: printers borrow, no increments or drops (0 in repro A). Exactness: full, since the
type gives names, field order, Char against Int, Float against Int, and the container kind.

**(b) Runtime type descriptor passed as a dictionary.** Code: one generic printer plus static descriptors (names,
field names, field classes, container kinds); smaller than (a) only past many printed types. Every function on a
`Printed` path takes an extra argument, a second calling convention beside monomorphization, which already removes
the need. WASM: smaller code, more data; similar total. RC: descriptors immortal, none. Exactness: full if the
descriptor has everything (a) knows. Only use: code that defeats monomorphization, which the compiler rejects today.

**(c) Printing from the heap header only.** Code: one runtime walker, smallest. RC: none. Exactness: poor. The header
(`rc, tag, nptr, cls`) has no constructor or field names; records and tuples are unboxed structs with no header;
Int, Float and Char fields are untyped words; Dict, Set and Array are indistinguishable from their trees. Output
would be like `<1> <ptr> 3`; Expect messages would be useless and every comparison with Elm fails.

## Recommendation

Keep (a); route the kernel to it. `Elm.Kernel.Debug.toString` (and `Elm.Kernel.Debug.log`) become aliases of
`elm/core:Debug.toString` / `Debug.log`, accepted only from `elm/*` and `elm-explorations/*` packages, which alone may
use kernel code. No printer, runtime or WASM change.

Slices:

1. **DBG-1 alias (small).** `Type.Dump`: record a `VarKernel Debug toString|log` use as a use of the `elm/core`
   name, so `Printed` reaches the owner; `Spec.Resolve` and `Spec.Expr`: resolve it like `VarDebug`. Tests: repros
   A and B on C and WASM against Elm; JS identity unchanged (Elm's kernel stays on JS).
2. **DBG-2 `Test.runThunk`.** C/WASM: call the thunk and wrap in `Ok`. Elm catches a `Debug.todo` crash and gives
   `Err`; Ficus has no exceptions, so a crash in a test ends the program. Needs a decision; recommend accept and record.
3. **DBG-3 re-sweep** elm-review and its 89 dependents (survey and supplement), with the row-variable fix if merged.
   `HtmlAsJson` (Test.Html) only if a ranked package needs it.
