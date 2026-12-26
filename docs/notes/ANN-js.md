# ANN-js: how much of Firmiana's JavaScript equals Elm 0.19.3's (2026-12-11)

For announcement claim 1 (drafts row 1). Firmiana: `bin/elmficHead` (d2557145). Elm: `bin/elm0193`.
Script: `firmiana-tests/ann_js.py` (`--work DIR`, `--summary`).

## Method

- Each program is compiled by both, in dev mode and with `--optimize`, and the two files are compared byte for byte.
- A package makes no JavaScript by itself, so each package gets a generated application: the package's source plus a
  module that mentions every exposed value and constructor (operators are not mentioned). 16 kernel/effect packages
  are used as a dependency instead.
- "Intended only" means `jsid_diff.py` explains every difference as one of the deliberate fixes of `jsid-expect.txt`.
  It is applied here to any program, not only the listed ones. A definition rewritten for the tail-loop fix is accepted
  as a whole.
- Offline: dependencies are pinned to cached versions, test-dependencies removed, `elm-version` bounds widened.

## Packages (`corpus/pkgs`, 1978)

| | packages |
|---|---|
| compared (Elm accepts) | 1912 |
| byte-identical (every mode that compiles) | **1128** (59.0%) |
| differ only by intended fixes | **781** (40.8%) |
| differ in any other way | **0** |
| Firmiana refuses | **3** (0.16%) |
| Elm refuses, Firmiana accepts | **0** |
| not compared: a dependency is not cached | 59 |
| not compared: both refuse the package | 7 |

39 of the 1912 use `Debug`, so both refuse `--optimize`; they are counted by their dev output.
Both refuse: abinayasudhir/html-parser, elm/html, elm/svg, jaredramirez/elm-select, r-k-b/elm-interval,
ryan-senn/elm-readability, smucode/elm-flat-colors.

## Applications (`corpus/apps`, 3 apps, 5 modules with `main`)

4 compile with Elm (the fifth is refused by both: NO MAIN). All 4 differ only by intended fixes; none is
byte-identical (large programs almost always reach one of the fixed functions). One of them uses `Debug`, so it is
compared in dev mode only.

## The intended differences (781 packages)

| fix | packages with it | example |
|---|---|---|
| DOM setter guards (COMPAT-3, #2032 #2060 #2144 #2245) | 611 | elm/virtual-dom |
| closures in tail-call loops capture their own iteration (COMPAT-2, #1813 #2268 #2017 #2221) | 297 | elm-community/list-extra |
| `target="_self"` links reach `onUrlRequest` (COMPAT-2, #2149) | 46 | elm/browser |

A package can have more than one. 461 have only the setter guards, which every program that sets a DOM property or
attribute gets.

## Firmiana refuses (3, one cause)

- `mdgriffith/elm-markup` 3.0.1: TYPE MISMATCH in `src/Mark/Edit.elm`.
- `the-sett/salix`, `the-sett/salix-aws-spec`: only because they depend on elm-markup.

The error is real. `editNested` ends in `editListNested ...`, so it returns an `EditOutcome (List (Nested _))`, but
`editListNested` (line 805) uses its result as an `EditOutcome (Nested _)` and conses it onto a list of `Nested`.
The two are mutually recursive and unannotated, which is where Elm 0.19.3 is unsound (presumably TY-1766, the only
recent change to this; not confirmed by running a build without the fix).

## Elm crashes

Two packages crashed `elm0193` once each in trial or full runs (ContaSystemer/elm-error-message,
dillonkearns/elm-review-no-primitive-type-alias) and compiled identically when run again. The script retries a crash once.

## Corpus size

`corpus/pkgs` already has 1978 packages, so nothing needs to be fetched for a "top 100".

## Proposed wording

> We compiled 1,912 published Elm packages with both Elm 0.19.3 and Firmiana. The JavaScript is byte-identical on 1,128
> of 1,912. On another 781 the only differences are our deliberate fixes for known Elm bugs. The remaining 3 Firmiana
> rejects, because of a type error in one library that Elm 0.19.3 fails to catch.

Short form: "byte-identical JavaScript on 1,128 of 1,912 packages; every other difference is a deliberate bug fix"
(then say that 3 are rejected).
