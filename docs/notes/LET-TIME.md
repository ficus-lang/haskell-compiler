# LET-TIME: a `let` after a custom type used as a `comparable` took 2^n

Branch `fix/lettime` from fix/pools 802f12d8. Case: n definitions after `first = key (Id 1)`, `Id` with `derive compare`.

## 1. Cause

Not the type checker. With output to C or `.types` the time was flat; it grew only where the module is elaborated for JavaScript
(`Firmiana.JsElab`: `--output=/dev/null`, `.js`). Counted in elmficPOOLS: a `let` was entered 2^(n+1) - 1 times (n = 4, 6, 8, 10, 12: 31,
127, 511, 2047, 8191), and every time its scope was elaborated twice.

`elabExpr` at a `let` elaborated the definition and its scope, and when the count of unresolved uses ("troubles") had grown it put the
state back and tried one copy of the definition per instance of its uses (JS-d3, scope 4), which elaborates the scope again. A
trouble that no copy takes away (JavaScript has no `comparable` at `Id`) made every enclosing `let` do that: T(n) = 2 T(n-1).
`first` is the innermost one, so each further definition doubled the work. With Int there is no trouble.

## 2. Fix

`Firmiana.JsElab.Needs` and `Firmiana.JsElab.LetChoice`. The rule is the same: as it is when that has no trouble, else copies when those have
none, else as it is. What is new is how the choice is found.

1. The outermost `let` is surveyed: everything is elaborated once as it is. No trouble: that is the result (as before, and as fast).
2. During the survey each trouble is noted as a clause: which enclosing definitions, if copied, take it away (a use of a copied name
   is monomorphic; a `==` at a variable that the definition is no longer generalized over), and which type variables its place
   has. A definition with troubles is elaborated at the instances of its uses too, unless some trouble has none of their variables:
   then copies cannot help. The two ways of each `let` are kept (by definition and instance).
3. Otherwise the state is put back and a second walk elaborates only what is chosen, with every choice known.

The second walk starts from the same state and makes the same choices, so fresh names, hoisted closures, facts and refusals are those
of before.

## 3. Checks

- `firmiana-tests/lettime/run.py` (gate step `lettime`): 23 shapes at 10, 20, 40 and 80 definitions, bytes allocated.
- `firmiana-tests/lettime/fuzz.py` (by hand, when JsElab changes): random `let` programs, objects, interfaces and error texts equal to
  those of a reference compiler.
  Equal on 16,800 modules (two versions of the fix; 2,400 of them at depth 3). Four faults put in on purpose (a clause dropped,
  instances confused, variables not renamed, the own name kept) gave 10 to 1,230 differences in 2,400 modules.
