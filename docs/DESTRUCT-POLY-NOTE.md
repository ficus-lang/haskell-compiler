# DESTRUCT-poly: the names of a let pattern are polymorphic lets

Branch fix/destruct-poly from ficus 74d0911a. Source: findings 1 to 3 of `ficus-planning/reviews/R2c-soundness.md`. Gate step `destruct`.

## The fault

```elm
( xs, _ ) = ( [ 1, 2 ], n )      -- xs : List number, generalized by Elm
g x = x :: xs                    -- a use at g's own variable
```

The old code (`Spec.DestructNumber`, `Spec.DestructShared`) bound the pattern at the instances that it could read off the uses in the let's
own body. A use in a local function is an instance in that function's variables, so it was not seen: the name was bound at the
default type (Int, or a reference) and read at the real one. Results: wrong numbers, segfaults, C that gcc refuses (finding 1). The
same for a use on the right hand side of another let pattern (finding 2), and the copies of a right hand side shared its local
functions (finding 3). With 74d0911a 34 of the first 59 cases fail.

## The change

`Firmiana.Mono.Spec.DestructPoly.rewrite`: when a pattern binds a name with a variable that is dead in this clone, the let means

```elm
_d = ( [ 1, 2 ], n )
xs = case _d of ( _x, _ ) -> _x
```

and `xs` is a polymorphic local value. Every use goes through the path of a written `xs = [ 1, 2 ]` (`resolve`, `viaClone`, `keyFor`,
`_pvK`), in local functions too. Other lets keep their path and their C text.

One difference from the literal rewrite. Generating these definitions would evaluate the right hand side once per instance of `_d`
(`( w, h ) = ( 3, 4 )` with both at Float made two) and add a function per name. So the instances are only collected
(`S.sHeld`); after the body, `groups` joins those that agree on their common variables, and each group is one evaluation and one
`case` that binds `_pvK` (`Spec.Expr.specDestructPoly`). Right hand sides after the first are lifted clones of their own, so their local
functions are not shared.

A use that is specialized after the let is done is not in a group: it is a clone of the definitions above. This happens in a `main` with
such a let around `Platform.worker { .. }`, whose `update` uses the names (case W9eWorker). The values are right, but the right hand side is
evaluated at every such use, not once at the start as in Elm, so a `Debug.log` in it prints at other times and more often. A written
`z = Debug.log "rhs" 2` there does the same. (The first version of this note said that no program gets there; that was wrong.)

Not rewritten: the direct call of one of the four kernel functions of `Spec.KernelResult` in a package (`( a, b, c ) =
Elm.Kernel.Parser.findSubString ..`, elm/parser): its type is free in the source but it has one representation.

A name whose whole type is a variable (only a right hand side without a value has it: `( model, k ) = Debug.todo ".."`) is a reference in
the pattern; where it is used as a record or tuple, `atUses` binds it at that class, as `specLet` does (cases T1TodoRecord, T5TodoShapes).
One such name used at two different struct types is refused by the class check; so is a written `model = Debug.todo ".."`.

Also changed:

* `Type.Dump` gives the marks analysis facts for the names of let patterns, so `==` and `Debug.toString` on a destructured value key it by its
  exact type (before: a refusal, case S01Equality). The variables of the pattern belong to it also where a local definition on the right
  hand side has them in its type (cases M1LocalEquality, M2LocalDebug).
* `Spec.Expr.specPat`: a record pattern whose row is dead has the empty row, as every other node (before: a refusal, case S07DeadRow).
* Removed: `Spec.DestructNumber`, `Spec.DestructShared`, `specDestructCopies`. `JsElab.Let.renameUses` stays (`JsElab` uses it).

Kept decisions: the right hand side runs once per type that its names are used at (rev 779) and at least once (since ONCE-1 only the first one prints its
`Debug.log` lines, docs/notes/COMPAT-ONCE.md section 6); LIFT-const's Float
rule (rev 776).

## The check

`Firmiana.Mono.ReprCheck`, in every compile to C, after the specializer: the representation class of a local variable at each use equals the class
at its binding, and it is bound. One linear walk; on the pilot parser (10 MB of C) the cost is below the noise of `perf stat`
(118.55 G instructions without, 118.52 G with), so there is no switch.

What it cannot see: it compares classes, and a list, a closure, a custom type are all references. Put on the old specializer it
reports 12 of the 59 cases (names that are a number or a struct); the wrong element or parameter class behind a reference
passes. A check that compares the exact types of binding and use would see those; the IR does not carry them.

## Older limits, not changed

From `ficus-planning/reviews/DESTRUCT-soundness.md`; the compiler before this branch has both.

* Finding 4: one function used at two types is two objects (rev 779), so `==` on two uses of it aborts with "Trying to use `(==)` on functions"
  where Elm finds the same JavaScript object and says True (`( p, _ ) = ( ( \x -> x + n, [] ), n )`, `Tuple.first a == Tuple.first b`
  for `a`, `b` = `p` at two types).
* Finding 5: a polymorphic let inside the right hand side of another one, each used at two types, doubles the code at each level (8 levels
  1 MB of C, 11 levels 4 MB). Lets in sequence are linear.

## Tests

`firmiana-tests/destruct`: the 53 programs of the review (R*), 7 more (S*), 5 of the review of this
branch (M*, T*, W*), Elm's output from 0.19.3; four legs (see run.py). RE7 and RE7p
print `h n - h n` instead of `h 0` (2 ^ 70 is 0 at 64-bit Int by decision). `letgen.py` makes random let patterns that hold functions,
records, lists and numbers, with local functions and one to three types per name; its `snippet` is also used by the generators of
`erase1` and `liftconst`. `erase1/cases/C15LetNumber.elm` is the bug that erase1's generator had to avoid (the literal `3` at Float).

Class check, hits: none on the 16 suite programs, the examples, test1, 240 random programs (erase1 60, liftconst 60, destruct 120) and the three
programs of `corpus/apps` that build as WASM pages (compiler-master API and Terminal, elm-compiler-in-elm Test; they use elm/http, which
the native target refuses). elm-spa-example (elm-explorations/markdown) is refused for C and WASM, as before, so it was not checked.

C text against the base: the suite and the pilot parser are byte identical. 14 example `.mono` files changed, and 12 programs of the identity
steps are in `identity-expect.txt` (elm/time's manager has such a let): clone numbers, their order and the names `_pvK`, the same functions.
