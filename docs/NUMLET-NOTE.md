# NUMLET: the `number` variables of a destructuring let

Branch fix/numlet (from ficus 5cb1c753), binary bin/elmficNUMLET.

## The bug

```elm
f : Int -> ( Int, { p : Float, q : String } )
f n =
    let
        ( r, _ ) =
            ( { p = 3, q = "x" }, n )
    in
    (\_ -> ( n, r )) ()
```

Elm generalizes the variables that a let pattern binds, like a definition: `r : { p : number, q : String }`, and each use of
`r` is an instance (a Float here). The specializer binds the pattern once, in the clone it is in. The `number` variable is not a
variable of the clone, so it counted as dead and was defaulted to Int: where `r` is bound it had the class of an Int record, at
its use the class of a Float record. A lifted lambda took the Float record as its capture and was called with the Int record
(gcc: "incompatible type for argument 2"). Without a lambda the C compiled, because C converts the integer to double, but the
right hand side was still evaluated at Int: `{ p = 2 ^ 70 }` printed 0, Elm prints 1.1805916207174113e+21.

> DESTRUCT-poly (docs/DESTRUCT-POLY-NOTE.md) replaced the code below: `Spec.DestructNumber` and `Spec.DestructShared` are gone, the names are
> polymorphic lets, and the second bullet of "Not covered" works.

## The change

`Firmiana.Mono.Spec.DestructNumber.destructNumbers` (called from `Can.LetDestruct` in `Spec/Expr.hs`): for every name the pattern
binds (variable, `as`, constructor and tuple parts, record pattern fields) it matches the recorded type of the pattern node
(the scheme) against the recorded type at each use of the name in the body (`matchT`, the instance), and collects the exact
type of every dead `number` variable. A variable whose uses all have the same exact type other than Int is added to the
environment of the pattern and of its right hand side, as a clone's key does; the body keeps the environment of the clone.
Nothing else changes (the entries are only for variables that this clone does not name, and never Int).

## Not covered (unchanged from before)

* ~~One `number` variable used at two different types~~: covered since COMPAT-fix1 (`docs/COMPAT-FIX1-NOTE.md`): the pattern is bound
  once per group of agreeing uses (`Spec.DestructNumber.destructCopies`, `Spec.Expr.specDestructCopies`), and the plain, `comparable`,
  `appendable` and row variables of the bound names are keyed by their uses too.
* A use inside a polymorphic local function (the instance is a variable of that function, not an exact type here): same.
* A use as the right hand side of another destructuring let (`{ w } = { w = Id (2 ^ 70) }` then `(Id v) = w`): that use is an instance with a
  variable of the second pattern. INTEG-12 left it at the 64-bit Int (`Id 0` where Elm prints `Id 1.1805916207174113e+21`, decision rev 775);
  with COMPAT-fix1's copies that Int copy was also read as a Float (gcc and clang printed different numbers, firmiana-post-28). INTEG-13
  (`Spec.DestructShared`): the variable is read off the uses of the second pattern's names (`v : Float`), so there is one Float copy and the
  output is Elm's. `eraseDefault` in `firmiana-tests/numlet` and `compatfix1/N1SharedLet` (a type that ERASE-1 does not erase) hold it.
* A variable that no use fixes (no use, or only dead uses) stays at Int.

## Tests

* `firmiana-tests/numlet` (examples step): nine functions (and eraseDefault), Elm's output in `expected/numlet.out`, gcc and clang, `--no-rc` and with
  FMNTEST_RC=1 (`ex-rcsan`).
