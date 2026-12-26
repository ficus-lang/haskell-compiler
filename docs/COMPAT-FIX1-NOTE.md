# COMPAT-fix1: native failures of the COMPAT-eco suite

Branch fix/compat-fix1 from integ/dec13b c8949800 (fix/compat1 is COMPAT-1's branch name). Source: `docs/compat-eco/FOLLOWUP.md` of the
workspace, repros in `tests/types/compat-eco/`. Gate step `compatfix1` (firmiana-tests/compatfix1/run.py, 10 cases, goldens from Elm 0.19.3).

## (1) A99: a destructuring let used at two number types

```elm
{ h } = { h = \x -> x - 3 }      -- then  ( h 5, h 2.5 )
```

> Since DESTRUCT-poly (docs/DESTRUCT-POLY-NOTE.md) the copies come from `Spec.DestructPoly` (groups of polymorphic let instances);
> `destructCopies` and `specDestructCopies` below are gone. The decisions stand (since ONCE-1 only one copy prints its `Debug.log` lines): one evaluation per type, one group when the uses agree.

Elm generalizes the names a let pattern binds. NUMLET (Spec.DestructNumber) specialized the pattern once, with the instance that all uses
agree on; when the uses disagreed the variable stayed at Int, so `h 2.5` called the Int clone of the lambda with a double's bits
(2.4999999999999987), `p / q` divided Int copies (2 for 2.25), and the lambda `\{ m } -> m + 1` had a dead row variable and no layout
(refused). Now `destructCopies` groups the uses by the instance they give every dead variable of the bound names, and when there is more
than one group, `Spec.Expr.specDestructCopies` binds the pattern once per group: the right hand side is specialized and evaluated again
for each copy (it is pure; a `Debug.log` in it prints once per copy), the first copy keeps the names, copy k binds `name$k`, and the uses
of the group are renamed (by region, `JsElab.Let.renameUses`; Elm has no shadowing). One group is the old path, unchanged.

## (3) segv-let-destruct-func-tuple

`( getter, setter ) = case loc of First -> ( .a, \x m -> { m | a = x } ) ...` gives `getter : { r | a : t, b : t } -> t` with `t` and
`r` generalized. ERASE-1 and LIFT-const are not involved (the crash stays with FIRMIANA_NO_ERASE=1 FIRMIANA_NO_LIFT=1, and with elmficPPARSE1).
NUMLET looked only at `number` variables: the plain `t` was dead, so the accessor took a record of references (`fmn_s_pp`) and was given
the Int record (fmn_dup(0xa)). The copies now key every dead variable of the bound names as Spec.Keys.keyFor does: `number`/`comparable`
by type, `appendable` by ByApp, a plain variable by its (boxed) class, a row by the layout of the use. Entries equal to the default (Int
for `number`, a reference for a plain variable) are left out.

## (4) segv-bytes-decoder-mixed-cycle

`treeDecoder = D.unsignedInt8 |> D.andThen tagDispatch`, `tagDispatch` reads `nestedDecoder = treeDecoder`. Spec.Keys.ordered orders a cycle
of values by the references that run at initialisation (`eagerRefs`); a lifted function only made into a closure was no dependency, but a
top level function was, so `nestedDecoder` was initialised first and read a NULL. Now a function of either kind that is not called is no
dependency.

## (5) the root module's main

Spec.Main.specialize took the first project module with a `main`, and the dependencies come first, so an imported module's `main` won.
It now gets the root module names (Make.hs: Build.getRootNames) and takes the `main` of the first root that has one.

## Not changed

* A93 (`f 3` is 0, Elm 1): Elm 0.19.3's REPL gives `f : number -> number1`, `g : number -> number -> number1`; nothing at `f 3` fixes the
  variable (Debug.log takes any type), so it is an unresolved `number` in Elm, evaluated by JavaScript as a Float. Firmiana defaults it to Int:
  a defaulting difference, not a bug.
* A87 (elm-unspecced): Firmiana prints only `x // 1: 0` (no Float copy of `x` is made, so its Debug.log does not show).
* Found: gcc 16 -O2 warns `-Wstringop-overread` in the runtime's `fmn_ap1_own` (the PAP branch, dead for a static closure that inlining
  makes visible), also with elmficINTEG12 on a program without a destructuring let; the compatfix1 gcc legs passed -Wno-stringop-overread until R2c-small 5: the runtime now ignores it with a pragma next to the one for `-Wfree-nonheap-object` (`runtime/fmn_closure.h`), and the test no longer passes the flag.
