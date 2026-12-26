# RP6: keying a row variable at an unapplied reference (design check)

Packages request (13), base ficus b1ea0315, repro `packages/sweep/repro/row-variable`.

## Cause

`use w` with `w : { r | width : Int } -> Int` and `use : a -> Int`. Nothing at this instance unifies `r`, so the solved node
type keeps a free `r`. `Spec/Keys.hs` `keyFor` (line 169) builds `t` from `subst`; a variable with no entry, or one that is
dead (not in the clone's `seEnv`), becomes `defaultKind KAny = TRef KAny` (`Type/Readout.hs` 355-373). For a `"row"` kind,
`rowFieldsT` (`Spec/Types.hs` 150) has no case for `TRef`, returns `Nothing`, and line 188 reports "cannot key the row
variable". RP5 keyed rows only when the use gives a layout.
The unused polymorphic let path (`Spec/Expr.hs` 409) hits the same gap.

## Shared soundness argument

A variable that is still free after the reference's own type and the enclosing clone's keys are applied is unconstrained by
the whole program: the outer type variables of the enclosing definitions are in `seEnv` and keyed, and a call anywhere
that passes a record to this instance would have unified `r` at inference time. By the substitution lemma, the program
stays well typed with `r := {}` (the closed record with only the scheme's own fields). Any layout is therefore a valid
instance; no value of the row type reaches this clone, so its field slots are never read with another layout. Other
instances get other keys. `applyDefault` already closes a record whose extension defaults to `TRef` (Readout.hs 368).

## Option A: empty layout in `keyFor` (recommended)

In the `kind == "row"` branch, when `t` is `TRef _` (no entry or dead), return `ByLayout []` silently. Keep the report for
every other shape that gives no layout (for example a live `TVar` without a layout in `seEnv`), since that is a real bug.
About five lines; the clone is the one the current fallback builds after its report. Covers the let path too.

## Option B: a row kind in defaulting

Add `KRow` to `Type.Readout.Kind` (or a row flag from `kindList`), and default a dead row variable to `TRecord {} Nothing`
instead of `TRef`, so `rowFieldsT`, `classOfT` and `mtypeOf` all see a closed record. Same argument; more uniform,
but it touches `Type/Readout`, `Type/Dump`, every `case` on `Kind`, and readout shared with JsElab. Too wide for one case.

`keyForM` (members, line 142) is a separate limit, out of scope.

## Modules

`compiler/src/Firmiana/Mono/Spec/Keys.hs` (`keyFor`) only; plus tests.

## Tests (`firmiana-tests/p1/cases`, against elm0193, `--no-rc` and `--rc` ASan)

- `rp6-unapplied`: the repro.
- `rp6-update`: `setW : Int -> { r | width : Int } -> { r | width : Int }` passed unapplied to `use`, and applied to
  a wider record (two clones).
- `rp6-extension`: `area : { r | width : Int, height : Int } -> Int` stored unapplied in a list, and applied
  to `{ width, height, depth }`.
- `rp6-higher-order`: `apply : (a -> b) -> a -> b`, `apply w { width = 3, name = "x" }` (the row fixed through `a`), and
  `List.map (\_ -> 0) [ w ]`, where `r` stays free.
- An unused local `let g = .width in 0` (the `Expr.hs` path).

Then `scripts/check_repros.sh` and the six (13) packages, for their next first error.

## Gates (proportional)

Build `elmficRP6`; `gates.sh` steps `p1` (22 cases), `attach`, `compat`, `derive`, `attach-wasm`; then `nq` `rp6-affected`.
Programs that compiled before keep their keys, so no full run.
