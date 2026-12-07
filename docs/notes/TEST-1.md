# TEST-1: `ficus test`

## elm-test (node-test-runner 0.19.1-revision12)

- **Finds:** every `.elm` file under `tests/` (or the given files, directories, globs), sorted by `localeCompare`. Module name = path under the one source directory holding it (`tests/` counts). Candidates: exposed lower-case values, in exposing-list (or, for `(..)`, definition) order; at run time those that are `Test`s stay.
- **Main:** generated application in `elm-stuff/`, dependencies + test-dependencies solved with elm/core, json, time, random. One `describe "Module"` per module, all in `concat`, then `Test.Runner.fromTest runs (Random.initialSeed seed)`.
- **Seed, runs:** random seed unless `--seed`; `--fuzz` 100.
- **Output, exit:** header, "Running N tests. To reproduce…", failures in test order, summary (duration, passed, failed, todos; todo texts only if nothing failed). 0 passed, 2 failed, 3 incomplete (todo, only, skip), 1 error. Exceptions are failures.

## Copied

All the above, monochrome only. `Format`, `Monochrome`, `Highlightable` and `Diff` are copied (BSD-3) so failure texts are equal. Not copied: watch, colour, JSON/JUnit, globs in quotes, parallel workers, `init`, `install`.

## Ficus has already

`Test.Runner`, `runThunk` (no catch: a crash ends the run), `Debug.toString`, `Random`, `Cli`/`Console`, native and WASM builds.

## Slice 1

1. Find files; compile them (no output).
2. Keep exposed values whose interface type is `Test` (replaces the run-time check).
3. Write `elm-stuff/ficus-test/` (elm.json, `.fic` main, reporter).
4. Build native (or `.wasm`, run by `wasmtime`), run, return its exit code.

## Slice 1 as built (2026-12-07)

`terminal/src/FicusTest.hs`, `FicusTest/Find.hs`, `overlay/test/`. Gate step `test1`.

- **Seeds:** `Test.Runner.fnvHash` multiplies past 2^53 and relies on JavaScript's rounding. It now rounds as `Random.peel` does (L31); before, every fuzz test got other values. Proposed as part of L31.
- **Equal to elm-test** (report byte for byte, each test's result; native and WASM): list-extra 219, elm-integer 134, elm-fast-dict 121, passing and with injected bugs. elm-pretty-printer 162 passing, native.
- **Differs:**
  - A crash in a test ends the run (exit 1), without naming the test.
  - `Fuzz.string` filters on `String.length`: code points here (L11), UTF-16 units in Elm, so the stream differs after an astral character goes over the limit. Open: keep, or count UTF-16 in that filter only (breaks `stringOfLength`'s promise).
  - core-extra does not build: `Expect.isJust` and `Test.Internal.toString` need more than the specializer's 64 instances. Any large suite can hit this.
  - todos are listed in test order (elm-test: the order its workers finish).
- **Not yet:** colour, `--watch`, `--report`, quoted globs, a project's native FFI settings, `Test.Html` (not tried).
