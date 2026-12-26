# FIX-samename: one name for two variables (12 December 2026)

Branch `fix/samename` from ficus e96a6a93. Found by T5-rules3 (`firmiana-tools/t5/check/issues/same-name`).

## The fault

In plain Elm two `case` expressions next to each other may bind the same name, and so may the scrutinee of a `case` and its branches.
The specializer gives every `let` its own name (`n@15:9`), but a pattern variable keeps its source name; that was safe because the C of a
branch is a block of its own. Rule (A) of `Firmiana.Mono.Inline` (`case` on a known constructor, `--rc` only) turns pattern variables into
`let`s, and a `let` is a declaration in the C block being written. Three results:

1. Two such `case`s in one expression: one C variable declared twice. GCC refuses the C ("conflicting types", "redefinition").
2. `case (case m of Just r -> if .. then Pair (r + 1) r else ..) of Pair r s -> ..`: `int64_t v_r = v_r + 1` in an inner block reads
   itself. **Silent**: the program printed 6006 where Elm prints 6005.
3. The pushed branch stands inside a binder of the same name; the Rc pass goes by names, and its check refused the program.

## The fix

- `CGen.Base` (`declare`, `local`, `scoped`, `indented`, `openFunction`): the C name of a variable is chosen where it is declared:
  `v_<name>`, or `v_<name>__2`, `__3`, .. when that name is declared in the same C block already or belongs to a variable still in
  scope. This holds for every pass that makes `let`s and for source names that look like generated ones (`r__2`).
- `Inline.keepApart`: before rule (A) pushes the branches into the scrutinee, the variables bound in the scrutinee that a branch names
  get fresh names (or the pattern variables do). Lifted lambdas use the variables of their owner by name, so a captured variable is not
  renamed; when nothing can give way the rule is not applied. Rule (T) does the same for the components of a tuple.

A program without such a pair of names gets the same C as before.

## Found on the way

`let n = q in ..` with `n` unused and `q` a record variable: the leaf split's dealias removed the last use of `q`, nothing dropped it,
and the count check refused the program (also with all names different). `Rc.Walk.rc` starts again when the dealias leaves a dead variable.

## Tests

Gate step `inlineq`: SameSibling, SameInner, SameRandom, SameAlias, SameFmn. `firmiana-tests/inlineq/fuzz.py` makes random programs of this
kind and compares with Elm 0.19.3 (by hand).
