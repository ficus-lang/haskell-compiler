# LIFT-const: constant values built once (C output)

Branch `feat/liftconst`, from `feat/erase1` 0e9155bd. Written before the code.

A function that builds the same value on every call (`oneOf [ symbol "+", succeed Done ]`, a constant list, record or constructor)
reads a top-level value instead, built once by `fic_init`. `FICUS_NO_LIFT=1` turns it off (the C is `elmficERASE1`'s);
`FICUS_LIFT_STATS=1` lists what was lifted and what was refused, and why.

**Where.** New module `Ficus.Mono.LiftConst`, after Known, Inline and Unbox, before Twin and Rc: it sees the final bodies and changes
nothing Known decides. Also with `--no-rc`. Known's rule F (closed data passed to a builder) stays; equal values, its and ours, share
one global.

**What may be lifted.** A sub-expression of a function body (lambdas included) that is:

| Rule | |
|---|---|
| Closed | no free local, no lifted function that captures one (`Free.freeVars`) |
| Total and cheap | literals, globals, constructors, records, tuples, lists, `let`, `if`, `case`, and exact calls of builders, constructors and the kernels below |
| Worth it | allocates (a call or a non-empty list); its class holds a reference |
| Bounded | at most 2,000 nodes of work, builders unfolded |

A **builder** is a function whose body is total and cheap, its parameters allowed: a least fixpoint, so a recursive function never is
one. A closure is not evaluated when built: the code of a lambda may do anything.

**Kernels allowed** (total, no effect): `Basics` arithmetic but `modBy`/`remainderBy` (crash on 0), `not and or xor`, comparisons only
at scalars or `String` (`==` on functions crashes), `++`, `List.cons`, `String.append`/`cons`, `Char.toCode`/`fromCode`, `Bitwise`.
Refused: `Debug.*`, `Task`, `Lazy` and cells (one shared cell is another program), `Vector` (mutable when unique), ports, other
kernels, calls of values or locals, calls with too many arguments.

So nothing lifted can crash, loop, print or depend on when it runs: building it earlier shows only in time and memory.

**Initialisation order.** A lifted value comes right after the last value its evaluation reads (through builders), else first. A value
whose initialisation reaches a lifted site through functions must come after it; if no order satisfies both, the program is not lifted
(`lift-order-fallback`).

**Counts.** Pinned, not immortal: an ordinary global holding one count, never unique (so never reused in place), dropped at exit in
test builds (0 live). Immortal static data would need C initialisers for closures and constructors.

**Threads (`FIC_MT`).** Made before the first spawn, so made sticky with the other globals (`fic_mt_stick_globals`).

**Known and code growth.** Known's limit (32 copies per function) and choices are unchanged. A lifted value costs one global and a small
initialiser; the site loses its building code; equal values in Known's copies share one global. Expected: less code; measured on the
pilot and on elm/parser.

**Tests.** Gate step `liftconst`: a case per rule and per refusal, random programs against `bin/elm0193`, `--rc`/`--no-rc`, gcc/clang,
ASan+UBSan, 0 live. Identity steps run with `FICUS_NO_LIFT=1`.
