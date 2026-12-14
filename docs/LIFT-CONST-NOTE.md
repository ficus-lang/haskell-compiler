# LIFT-const: constant values built once (C output)

Branch `feat/liftconst`, from `feat/erase1` 0e9155bd; binary `elmficLIFT1`.

A function that builds the same value on every call (`oneOf [ symbol "+", succeed Done ]`, a constant list, record or constructor)
reads a top-level value instead, built once by `fic_init`. `FICUS_NO_LIFT=1` turns it off (the C is `elmficERASE1`'s);
`FICUS_LIFT_STATS=1` lists what was lifted or refused, and why.

**Where.** `Ficus.Mono.LiftConst`, after Known, Inline and Unbox, before Twin and Rc: it sees the final bodies and changes nothing
Known decides. Also with `--no-rc`. Known's rule F stays; equal values, its and ours, share one global.

**What may be lifted.** A sub-expression of a function body (lambdas included) that is:

| Rule | |
|---|---|
| Closed | no free local, no lifted function that captures one |
| Total and cheap | literals, globals, constructors, records, tuples, lists, `let`, `if`, `case`, partial applications (a closure), exact calls of builders, constructors and the kernels below |
| Worth it | allocates; its class holds a reference |
| Bounded | at most 2,000 nodes of work, builders unfolded |

A **builder** is a function whose body is total and cheap, parameters allowed: a least fixpoint, so a recursive function never is one.
A closure's code does not run when it is built.

**Kernels allowed:** `Basics` arithmetic but `modBy`/`remainderBy` (crash on 0), `not and or xor`, comparisons only at scalars or
`String` (`==` crashes on functions), `++`, `List.cons`, `String.append`/`cons`, `Char.toCode`/`fromCode`, `Bitwise`, sized arithmetic.
Refused: `Debug.*`, `Task`, `Lazy` and cells (a shared cell is another program), `Vector` (mutable when unique), other kernels, calls
of values or locals, over-application. So nothing lifted can crash, loop or print.

**Initialisation order.** A lifted value comes right after the last value its evaluation reads, else first. A value that may reach it
(any reference, through functions and values) must come after it; one that cannot be placed so is refused ("order") and the pass reruns.

**Counts.** Pinned: an ordinary global with one count, never unique (never reused in place), dropped at exit in test builds (0 live).

**Threads (`FIC_MT`).** Made before the first spawn: sticky with the other globals.

**Code.** Known's limits and choices are unchanged; a lifted value costs a global and an initialiser, the site shrinks.

**Tests.** Gate step `liftconst`: 9 cases (every rule and refusal, order, threads, cells, faults), 60 random programs against
`bin/elm0193`, `--rc`/`--no-rc`, gcc/clang, ASan+UBSan, 0 live. Identity steps run with `FICUS_NO_LIFT=1`.

**Results** (instructions, allocations, `.text`; against `elmficERASE1`).

- Pilot, translated parser per round: -2.2%, -3.3%, +1.2% (424 sites). Known already makes the constant parsers static closures; the
  rest capture positions or call keyword values. Interfaces: equal.
- elm/parser test `parse`: -1.0%, -3.5%, +0.1% (ERASE-1: +10% code). `sums_parser` -3.5%, -4.5%; `mandel` -3.5%, -23.5%.
- 27 programs: -0.25%, -0.90%, -0.36%.
- Two apparent losses (pilot interfaces +6%, `dict` +6.5%) are GCC no longer inlining the `static inline` `fic_alloc`/`fic_free_obj`
  at some sites of the changed file; with `--param inline-unit-growth=400` both builds are equal there (and 6-13% faster).

**Floats (rev 775, INTEG-12).** A constant that holds a Float at any depth is neither lifted nor shared (`Ficus.Mono.LiftFloat`; also not the rule F values that hold one): two equal literals would be one object, and `==` takes the identity shortcut, so `[ nan ] == [ nan ]` was True (Elm: False). The MIR has classes, not types: a value "holds a Float" when a node of it has class f64 (or a struct with one), or it refers to a clone that does. `let xs = [ nan ] in xs == xs` stays True. Case `L10Float`. Pilot parser, user instructions of the same run: 1.6386 Gi before, 1.6470 Gi after (+0.5%).
