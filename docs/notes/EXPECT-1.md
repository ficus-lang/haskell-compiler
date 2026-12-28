# EXPECT-1: tests written in the source file

`{-# EXPECT expression #-}` (or `{- # EXPECT expression # -}`, as elm-format writes it) at the top level of a `.fmn` or `.elm`
module is a test that `fmn test` runs, on native code and with `--target=wasm`. The design is W7-TOOLING-DESIGN.md section 4
with these differences: no JavaScript backend, no synthetic module per tested module (one program for all), and
`EXPECT_CRASH` / `EXPECT_OUTPUT` are reported as "not run yet".

## What is a pragma
A block comment that is not inside another comment, a string, a character or a shader literal, begins `{-#` or `{- #`, then the
word, and ends `#` before its `-}` (white space before the `-}` is allowed). The expression cannot hold an unbalanced `{-` or
`-}`, even in a string, as in any block comment; write such a text in two parts, `"{" ++ "-"`.

## Comments that look like a pragma and are none (EXPECT-FIX)
A comment on the left margin that begins `{-#` or `{- #` and a word starting with EXPECT, in any case of letters, but is not a
pragma, is an error of `fmn test`: `ERROR path:line: message`, exit code 2, and the other tests run. Indented, inside another
comment or in a string it stays a comment. The messages:

- ``a `{-` in a string opens a second comment: write the text in two parts, "{" ++ "-"``
- ``a `-}` in a string ends the comment early: write the text in two parts, "-" ++ "}"``
- ``a `{-` or `-}` in this pragma has no partner`` (the same two faults outside a string, e.g. in a `--` comment)
- ``this pragma is not finished: it needs `#-}` at its end``
- ``this comment ends at a `-}` with no `#` before it: a pragma ends with `#-}` ``
- ``` `EXPECTS` is not a pragma: write EXPECT, EXPECT_CRASH or EXPECT_OUTPUT ```
- `a space is needed after EXPECT`
- `this pragma has no expression`
- ``this module does not parse, so its expectations are not run; `fmn make PATH` shows why``

When the writer's `#-}` can be found (the first that no string or comment holds) and is not the comment's own end, the builds of
`fmn test` read the pragma up to it as white space, so the module parses and its other expectations run. A module is reported as
not parsing, and left out, when its text has `{-# EXPECT` anywhere and it either has no pragma to run (also one swallowed by an
unfinished comment) or has one of the errors above. A broken module without that text is not looked at, as before. A broken
module with good pragmas only still ends the run with the compiler's errors.

## How the expression gets into the module (choice: declarations added after parsing)
In the builds of `fmn test` only (environment variable `FIRMIANA_EXPECT_BUILD`), `Build.parseFor` calls `Parse.Expect.inject`
for the modules of the project. It adds, per pragma, an exported function that returns `[]` when the expression holds:

    fmnExpect1 () = (\a b -> if a == b then [] else [ Debug.toString a, Debug.toString b ]) <left> <right>   -- a comparison
    fmnExpect1 () = (\a -> if a then [] else [ Debug.toString () ]) <expression>                             -- anything else

- The expression is parsed from a copy of its text placed at its own line and column, so every report points at the pragma.
- A comparison: exactly one of `== /= < > <= >=` and no `&& || <| |>` outside parentheses. Each side is evaluated once.
- The C back end tells the nodes of a module apart by their regions (`Type.Recorder`), so no expression is used twice, and the
  added lambda is parsed from text placed after the last line of the file.
- When such a module fails to compile, it is compiled once more as `if <expression> then [] else []`, and those errors are
  shown: each appears once and reads as the user wrote it.
- Names: `fmnExpect…` and the `Debug` alias get an `X` appended while the source holds that text.

`fmn make` and `fmn run` never set the variable: same C and JavaScript as without the pragmas (gate step `expect`), and as the base compiler gives. The only new work in `make`
is one look at the environment per module (instructions of a small `make` within 0.02% of elmficINTEG38).

## Choices
- **Files searched:** the source directories and `tests/`; with file or folder arguments, those only.
- **Without elm-explorations/test:** expectations run alone. A file under `tests/` that imports `Test`, or a project with no
  pragma either, gets the old "you must have elm-explorations/test" message.
- **Build folder:** `elm-stuff/firmiana-expect` when there are expectations (its cached modules hold the added functions),
  else `elm-stuff/firmiana-test` as before. Nothing is written in `src/`.
- **Crashes:** the program writes one line per expectation. When it stops early, the next one in order is the culprit: it is
  reported as CRASH with what the program wrote to stderr, and the program is started again after it. So the others, in the same
  module and later ones, still run. There is no time limit: an expectation that loops hangs the run.
- **Exit code:** 2 when an expectation fails or crashes, or a pragma is not well formed; 1 when a suite crashed or nothing compiled.
- **`--report=json`** (new for `test`): compiler errors as `make` gives them; on stdout one object
  `{"type":"expect","passed":,"failed":,"crashed":,"skipped":,"errors":,"results":[{"path","line","status","module",
  "expression","left","right","message"}]}` with status `pass`, `fail`, `crash`, `skipped` or `error`. A suite's own report has no JSON form: it goes to
  stderr, and so does `Debug.log` output.
- **Effect modules** (kernel packages only) cannot be built by `fmn test`: their expectations are listed as skipped.

## Code
`compiler/src/Parse/Expect.hs` (finding and adding), `terminal/src/FirmianaTest/Expect.hs` (the program, running, reports),
small hooks in `builder/src/Build.hs` and `terminal/src/FirmianaTest.hs`. Gate step `expect` (`firmiana-tests/expect/run.py`).
