# COMPAT-ONCE: a polymorphic value used at two types

Design note. Base integ/dec15 a34179c3; measured with `elmficINTEG14` against `elm0193`. Programs and counting
script: now `firmiana-tests/once/cases` and `firmiana-tests/once/count.py`; the timing programs and the nested ones that Elm rejects: `docs/notes/compat-once/`.

**State: ONCE-a, ONCE-c and the start order (section 5) are built, section 6. ONCE-b is for after the release.** Sections 1 to 5 are the
note as it was decided on.

Elm evaluates the right-hand side of a definition once. In C and WASM the specializer makes one instance of a polymorphic value per
type it is used at, and evaluates each. JavaScript from `.elm` files is not affected.

## 1. What differs

| Program | Elm | C |
|---|---|---|
| Ord: `z = Debug.log "rhs" 2` at Int and Float | one `rhs` | two, before the first use |
| Pat: the same, let pattern | one | two |
| Top: top-level values | one each | two; the second after other values' logs |
| Phan: `Tag a = Tag Int` at three types | one | three |
| WrkOne: `let z = .. in Platform.worker ..`, `update` uses `z` at **one** type | one, at the start | one per update |
| Wrk, W9eWorker: the same at two types | one | 2; 4 to 6 per update |
| WrkMono: the same, `z` not polymorphic | one | one |
| E7: `p = ( \x -> x + n, [] )` at two types, `==` on the functions | `True` | stops: "Trying to use `(==)` on functions" |
| E8: `p = ( [], [ nan ] )` at two types, `==` on the NaN lists | `True` (same object) | **`False`** |
| Big: `Debug.log "rhs" (2 ^ 70)` at Int and Float | `1.18e21` | `1.18e21` and `0` |

E8 is a silent wrong result, not in the list of known differences.

**Time.** A loop of 1.2e9 steps: 0.54 s used at Int, 1.37 s at Int and Float (Elm 0.75 s).

**Nesting.** Each level doubles, and a `Debug.log` around the value adds uses. Prints of the innermost value: 32 at 4 levels (Elm 1), 512 at 8, 2048
at 10 (3.5 MB of C, 5.3 s). Elm 0.19.3 rejects the programs tried with 5 or more levels (TYPE MISMATCH); Firmiana accepts them.

`--optimize` refuses `Debug.log`, so release builds differ only in time and `==`.

## 2. How often

Counted in the `.mono` listing: values without parameters with more than one instance in one owner. "Work": the right-hand
side has a call, `case` or `if`.

| Programs | Top-level repeated | with work | Let repeated | with work |
|---|---|---|---|---|
| compiler-master API | 26 of 834 | 3 | 0 of 25 | 0 |
| compiler-master Terminal | 29 of 955 | 4 | 0 of 25 | 0 |
| elm-compiler-in-elm | 59 of 677 | 2 | 1 of 36 | 0 |
| self-hosted compiler (13 Dec) | 14 of 1249 | 1 | 4 of 124 | 3 |
| 1,393 test programs (compat-eco, examples, library, 2 of `compat`) | 86 of 6288 | 4 | 26 of 420 | 8 |

- No repeated value has a `Debug.log` in its own body; none is the worker case.
- In the large programs the top-level ones are empty containers, functions, decoders and IO actions: cheap.
- The three lets with work (`Hoist.origRes`, `Hoist.uniqueDefs`, `Known.start`) are the only real repeated work there. Their variables
  belong to containers that are always empty.
- Not counted: elm-spa-example (refused for C), the other `compat` programs (not built by my script), packages without `main`.

## 3. The ways

| Way | Fixes | Leaves | Size (estimate), risk | Run time |
|---|---|---|---|---|
| A. One shared representation, converted at each use | log, time, nesting | `number` range; `==` on wrapped functions | large, high | a copy per use, a wrapper per call |
| B. Evaluate at one type, convert `number` | log, time | wrong numbers | medium, high | a copy per use |
| C. One instance where the variable cannot matter | log, time, nesting, E7, E8 | `number`, functions over the variable | 150 lines, medium | none |
| D. `Debug.log` silent in later copies | log, also nested | time, `==` | 150 lines, low | none in release |
| E. Function identity kept through copies | `==` on functions | the rest | medium | a word per closure |
| F. Worker functions specialized while the let is open | worker case | the rest | 80 lines, low to medium | faster |
| G. Limit with a message for nested lets | compile time | the rest | small, low | none |
| H. Document only | nothing | all | none | none |

**B is unsound.** At Int, `2 ^ 70` is 0; converted to Float it is wrong where C is right today. From Float to Int,
`2 ^ 53 + 1` loses its last digit, against the 64-bit Int decision.

**C needs no conversion.** A value that has type `List a` for every `a` holds no `a`. If `a` occurs only as data, never inside a function
type, all instances have the same bits. Tested by editing the generated C (`--no-rc`, ASan, UBSan): with the later instances replaced
by the first, E7, E8 and Phan print what Elm prints.

The rule is per variable, custom types expanded. Excluded: `number`, variables with attached functions (`.fmn`), row variables, and
variables under kernel types except `List` (an empty array stores a tag from its maker; also vectors, decoders, tasks, `Html`, `Lazy`).

## 4. Recommendation: F, C and D; document the rest

This should give Elm's `Debug.log` output for every program in section 1, fix E7 and E8, and remove the repeated work of the
worker case and of the three lets.

To document: `number` values and function values used at two types are computed once per type (time only); `==` between two
instances of a function whose own type has the variable stops; nested `number` lets double per level. No limit (G) now.

### Slices

1. **ONCE-a (F).** Clone `update`, `subscriptions`, `view` and the URL functions before `specLet` and `specDestructPoly` close the window in
   `main`; `workerPhase` only appends them. The uses become captured variables, as in WrkMono. Clone numbers change
   (`identity-expect.txt`).
2. **ONCE-b (C).** New module `Spec.OneInstance` finds the variables that cannot matter; `keyFor` gives them the default. A wrong
   rule means a memory fault, and `ReprCheck` sees only classes: this slice needs a soundness review.
3. **ONCE-c (D).** New module after `ordered`: later instances run with a counter raised (per thread with `FMN_MT`), and `fmn_log` is silent
   meanwhile. Emitted only where a `Debug.log` can be reached. For `number` the Float instance must be the one that prints (Big).

### Tests

- Gate step `once`: these programs against Elm, `--rc` and `--no-rc`, sanitizers, 0 live, WASM; `Browser.element` over several updates.
- ONCE-b: one case per excluded kind; `letgen.py` with phantom variables and empty containers.
- ONCE-c: a log inside a returned function, nested lets, a worker thread.
- `destruct/run.py` without `PER-TYPE` and `AT-USE`; the fixed point; the count again.

## 5. Separate finding

Top-level values also start in another order without polymorphism: in TopMono Elm logs `a b c d`, C `a c b d`.

## 6. ONCE-1: what is built

**ONCE-a** (`Firmiana.Mono.Spec.WorkerWindow`). The clones of `update`, `subscriptions`, `view` and the URL functions are made when the first
`let` around the worker call is about to close (`beforeClose`, from `specLet` and `specDestructPoly`), once; `workerPhase` appends them. For
the browser programs the worker call is in the overlay and the functions of the record are specialized in `main`'s window already.

**ONCE-c** (`Firmiana.Mono.Once`, after the specializer). Of the instances that one function makes of a value one prints: that with the
most variables at Float, else the first. It is evaluated first, so a crash comes after Elm's lines. The right-hand sides of the others
become `hush 1; let _hushN = .. in (hush -1; _hushN)`; `hush` adds to `fmn_hushed` (`runtime/fmn_debug.h`, `FMN_TLS` with `FMN_MT`) and `fmn_log`
returns while it is above 0. A function in the value runs later and prints. The same for top level values. Only a value that can reach a `Debug.log` is
changed, or one that captures a reference (it may hold a function that logs) in a program that has a `Debug.log`.

**Start order** (`Firmiana.Mono.Spec.ElmOrder`, 70 lines). Elm's generator walks from `main` depth first and puts a definition after all it
refers to, also inside its functions; the references are visited by name, then module, then package, shorter names first, then by
bytes. The walk here does that when at least two top level values can print at the start (the instances of one value start together), else the order (and the C) stays.

**Found with it** (`Firmiana.Mono.WrapperMain`): `let _ = Debug.log ..` or a constructor pattern around a worker in `main` was refused, and a `let`
that nothing uses lost its line. Both now equal Elm.

**Left**: E7 and E8 (ONCE-b; known differences in the step); time, and code size of nested lets, per type as before; the instance at Int computes
with 64 bits (Big prints `int: 0`, a decision of its own).
