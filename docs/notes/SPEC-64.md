# SPEC-64: the specializer's limit of 64 instances

## Cause

`keyLimit = 64` counted every instance of a definition. It was there to stop an unbounded specialization (polymorphic
recursion through an exact-type key, STAGE3-DESIGN (f)); `typeSizeLimit` (4000 parts) only stops a type that doubles. The
count also stopped ordinary programs that use one generic function at more than 64 types.

## Now (`Firmiana.Mono.Spec.Growth`)

Each clone records the chain of clones that first asked for it. An instance counts only when its chain holds the same
definition at a smaller key (size: the parts of its key and of the enclosing clones' variables). At most 64 such instances of
one definition; others are not limited. One message per definition.

It still ends every specialization: an endless set of clones needs an endless chain, and one definition's key size on it has
no upper bound. The count is per definition, so a recursion at two larger types stops before it doubles 64 times.

Not guarded (finite, but possible): definitions without recursion that each call the next at two types make 2^n instances.

Cases: `firmiana-tests/grow1` (doubling), `grow2` (linear), `grow3` (rows), `grow4` (two larger types), `grow5` (more than 64
instances that do not grow, and one finite growing recursion).

## Results (2026-12-07, elmficSPEC1)

compiler-master (`src/Terminal/Main.elm`): 14187 instances of 11077 definitions, 4 over 64, the most 137
(`FmnOverlaySort.listSortWith`).

| output | time | peak memory | size |
|---|---|---|---|
| `.wasm` | 239 s | 5.2 GB | 18.7 MB |
| native and C: refused, `elm/http` has no native client | | | |
| C, copy with a stub `Http` module | 61 s | 5.0 GB | 41 MB of C |
| native executable, same copy | 172 s | 5.5 GB | 10.3 MB |

The `.wasm` stops with "Http needs the browser host". With the stub the native program and Elm's JavaScript both print nothing
and run until stopped: this checks the build, not the behaviour.

core-extra (`fmn test --seed=7`): 4783 instances of 2327 definitions, 10 over 64, the most 154 (`Expect.isJust`). Native
34 s (2.4 MB), WASM 56 s (4.1 MB). 622 tests: elm-test passes 622; Firmiana passes 616 and fails 6, native and WASM alike:

- `maxSafeInteger`, `minSafeInteger`, `toFixedSignificantDigits`: 64-bit Int.
- `encoded string length`: `String.length` (L11).
- `Result.Extra.toTask` Ok and Err: `Task.succeed 1 == Task.succeed 1` is False in Firmiana, True in Elm (also before this
  change; open).

list-extra, which built before: the same runner byte for byte, no change in time or memory.
