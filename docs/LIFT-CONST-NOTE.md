# LIFT-const: constant values built once (C output)

Branch `feat/liftconst`, from `feat/erase1` 0e9155bd; binary `elmficLIFT1`.

A function that builds the same value on every call (`oneOf [ symbol "+", succeed Done ]`, a constant list, record or constructor)
reads a top-level value instead, built once by `fmn_init`. `FIRMIANA_NO_LIFT=1` turns it off (the C is `elmficERASE1`'s);
`FIRMIANA_LIFT_STATS=1` lists what was lifted or refused, and why.

**Where.** `Firmiana.Mono.LiftConst`, after Known, Inline and Unbox, before Twin and Rc: it sees the final bodies and changes nothing
Known decides. Also with `--no-rc`. Known's rule F stays; equal values, its and ours, share one global.

**What may be lifted.** A sub-expression of a function body (lambdas included) that is:

| Rule | |
|---|---|
| Closed | no free local, no lifted function that captures one |
| Total and cheap | literals, globals, constructors, records, tuples, lists, `let`, `if`, `case`, partial applications (a closure), exact calls of builders, constructors and the kernels below |
| Worth it | allocates; its class holds a reference |
| Bounded | at most 2,000 nodes of work, builders unfolded; builds at most 64 KB (bytes of strings, cells of lists; `Firmiana.Mono.LiftBytes`) |

A **builder** is a function whose body is total and cheap, parameters allowed: a least fixpoint, so a recursive function never is one.
A closure's code does not run when it is built.

**Kernels allowed:** `Basics` arithmetic but `modBy`/`remainderBy` (crash on 0), `not and or xor`, comparisons only at scalars or
`String` (`==` crashes on functions), `++`, `List.cons`, `String.append`/`cons`, `Char.toCode`/`fromCode`, `Bitwise`, sized arithmetic.
Refused: `Debug.*`, `Task`, `Lazy` and cells (a shared cell is another program), `Vector` (mutable when unique), other kernels, calls
of values or locals, over-application. So nothing lifted can crash, loop or print, and (R2c-small 1) none can build a huge value in `fmn_init`: `d s = s ++ s`, `d8 (d8 (d8 (d8 (d8 "x"))))` in a branch that is never taken would be 2^40 bytes. `Firmiana.Mono.LiftBytes` estimates the size (literal lengths, sums through `++`, the builders called) and the expression is refused above 64 KB ("size over"). Case `L12Size`.

**Initialisation order.** A lifted value comes right after the last value its evaluation reads, else first. A value that may reach it
(any reference, through functions and values) must come after it; one that cannot be placed so is refused ("order") and the pass reruns.

**Counts.** Pinned: an ordinary global with one count, never unique (never reused in place), dropped at exit in test builds (0 live).

**Threads (`FMN_MT`).** Made before the first spawn: sticky with the other globals.

**Code.** Known's limits and choices are unchanged; a lifted value costs a global and an initialiser, the site shrinks.

**Tests.** Gate step `liftconst`: 9 cases (every rule and refusal, order, threads, cells, faults), 60 random programs against
`bin/elm0193`, `--rc`/`--no-rc`, gcc/clang, ASan+UBSan, 0 live. Identity steps run with `FIRMIANA_NO_LIFT=1`.

**Results** (instructions, allocations, `.text`; against `elmficERASE1`).

- Pilot, translated parser per round: -2.2%, -3.3%, +1.2% (424 sites). Known already makes the constant parsers static closures; the
  rest capture positions or call keyword values. Interfaces: equal.
- elm/parser test `parse`: -1.0%, -3.5%, +0.1% (ERASE-1: +10% code). `sums_parser` -3.5%, -4.5%; `mandel` -3.5%, -23.5%.
- 27 programs: -0.25%, -0.90%, -0.36%.
- Two apparent losses (pilot interfaces +6%, `dict` +6.5%) are GCC no longer inlining the `static inline` `fmn_alloc`/`fmn_free_obj`
  at some sites of the changed file; with `--param inline-unit-growth=400` both builds are equal there (and 6-13% faster).

**Floats (rev 775, INTEG-12).** A constant that holds a Float at any depth is neither lifted nor shared (`Firmiana.Mono.LiftFloat`; also not the rule F values that hold one): two equal literals would be one object, and `==` takes the identity shortcut, so `[ nan ] == [ nan ]` was True (Elm: False). The MIR has classes, not types: a value "holds a Float" when a node of it has class f64 (or a struct with one), or it refers to a clone that does. `let xs = [ nan ] in xs == xs` stays True. Case `L10Float`. Pilot parser, user instructions of the same run: 1.6386 Gi before, 1.6470 Gi after (+0.5%).

**Decoders (L37, R2c-small 2).** `==` on two decoders compares the constants of `Json.Decode.succeed` and `null` structurally, as Elm
does, so `D.succeed [ 1 ] == D.succeed [ 1 ]` is True (before: False for lists, tuples, records, `Maybe` and custom types, the documented
deviation L37) and the answer no longer depends on lifting: LIFT-const shares equal constants, and `FIRMIANA_NO_LIFT=1` gives the same. The
`succeed` and `null` calls are keyed by the exact type of the constant, and a constant that is a reference carries the generated `==` of
that type (`fmn_jd_const`, `Firmiana.Mono.CGen.JsonEq`); a type with no structural `==` in the generator (an opaque kernel type) is still
compared by identity. `Firmiana.Mono.LiftObserve`, which kept lifting out of decoder calls, is gone. Case `L11Decoders` (`one`/`two` of
the R2c review through a `let`, and the cases of `K-decoder-equality-constants`).

**Html.Lazy and shared arguments (R2c-small 4).** `Html.Lazy.lazy view [ 1, 2, 3 ]` makes a new list on every render in Elm, so the
arguments differ by identity and `view` runs again. With LIFT-const the list is one lifted value, so the cached node is used and `view`
does not run. The output is the same; only a `Debug.log` (or another effect) inside `view` shows it. An accepted difference, as the
other optimisations that save work (Known, Inline).

INTEG-14: the size estimate (Firmiana.Mono.LiftBytes) unfolds builders only, also in the body of a value that is read; what any other function
returns counts as 1 KB. Before, such a body was unfolded 50 calls deep, recursive functions too: exponential time and memory in the compiler
(case L14ValueRead).
