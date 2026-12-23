# READ-ORDER: reads before the use that consumes the value

Request 10 of `bench/notes/PERF-OUTLIERS.md` part 3 (workspace). Branch `perf/read-order` from 20e8e885. Modules:
`Ficus.Mono.ReadOrder` (the rule), `Ficus.Mono.ReadOrderCheck` (its checker), `Ficus.Mono.ReadOrderFault` (faults). Off with
`FICUS_NO_READORDER=1`: the C of the compiler before, byte for byte. `FICUS_READORDER_STATS=1` prints the functions with moved reads.

## The problem

    step i v = ( Vector.push i v, Vector.length v )

Operands are evaluated from left to right. At the push `v` is still needed, so the push gets a count of its own, sees two owners and
copies the vector: a loop of n pushes is quadratic. With the length in a `let` before the tuple every push is in place.

## The rule

For the operands of one call, constructor, tuple, record or list: when an operand consumes a value (a variable that owns its count, or a
field of one), nothing after the expression needs that value, no other operand holds it, and **every** use of it in the later operands is
a read that can move, the reads go into `let _ro<N>` around the expression, in their order. A read can move when

- it is evaluated whenever its operand is: not in a branch of an `if` or `case`, not in the second operand of `&&` or `||` (a whole
  `if`, `case` or `&&` may move);
- it does not consume the value;
- it is total. Allowed: `Vector.length`, `String.length`, `JsArray.length` (so `Array.length`), arithmetic, `//`, `modBy` and
  `remainderBy` by a literal, bit operations, comparisons of numbers and characters, fields, constructors, `if`, `case`, `let`, and calls
  of functions whose body is all that. `unsafeGet` only inside a test 0 <= i < length v, as `Vector.get` has it. Not allowed: Debug,
  recursion, calls of unknown functions, comparisons of other types, every other kernel.

The smallest part of the operand moves: of `modBy k (Vector.length v)` only the length, so what can crash or print stays in its place.
Reads that are only a field of a record move with others but are no reason to move (the leaf split deals with them).

It runs in `Ficus.Mono.Rc.Top`, between the borrow inference and the walk that inserts the counts. Only within one expression: two
`let`s written in the wrong order are left as they are.

## The check

`ReadOrderCheck` runs in every compile with counts, on the clones that changed. Each moved read is total by the checker's own table and its
own reading of the tests around an `unsafeGet`; it is used exactly once, at a place that is always evaluated, and none of its variables is
bound again on the way; and with the reads put back the clone equals the one before the pass, node by node. `RcCheck` then checks the
counts of the result, which includes that a moved read still finds its value alive.

Faults (`ficus-tests/rccheck_faults.py`, step rcfaults): `FICUS_RC_MUTATE=oN`, five for each moved read (crashes, an index without a
test, another variable, evaluated twice, used in one branch only), for `ReadOrderCheck`; `qN`, a moved read put back behind the use that
consumes, for `RcCheck`. An accepted `qN` would also mean a move that gained nothing.

Test: `ficus-tests/readorder` (gate step `readorder`).
