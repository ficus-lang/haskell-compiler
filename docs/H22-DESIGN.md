# H22: compile time evaluation and guaranteed specialisation (design note)

20 Dec 2026, branch `design/h22` from `ficus` e1eb9dce. Document only: nothing was built or run. Tags: **[src]** read in the
sources at e1eb9dce; **[dec]** stated in the decisions file (line numbers of `ficus-planning/archive/Firmiana-Design-Decisions.md`);
**[unverified]** not checked in the code. The user's benchmark sources (PrimesBench C, the three Roc variants and the
generator of variants A and B) were read in place, outside the repository; nothing of them is copied here.

## 0. Summary

- **Evaluator:** `Firmiana.Mono.Eval`, an interpreter over Mono, run before Known. It evaluates top level values, and later
  closed calls in function bodies, under a step and memory budget. If it cannot finish, the value is computed at run time
  as today. It never causes a compile error.
- **Output:** results become closed constructor trees in ordinary Mono nodes. CGen emits them as static C data at
  `FMN_IMMORTAL`. WASM uses the same C, and JS is unchanged (its backend works on the Opt graph). A verify mode builds
  every value both ways and compares them.
- **Guaranteed specialisation:** `{-# SPECIALIZE f p1 p2 #-}` gives one copy of `f` per distinct known value of the
  named parameters. It ignores the H16 budgets up to a hard cap and warns about every call it cannot specialise. To Elm it
  is a comment.
- **L3:** a consuming width cast `Vector Word8 <-> Vector Word64`, zero copy when the vector is unique, plus
  `Vector.countBits`.
- **Acceptance:** a Firmiana PrimesBench at L0 to L3. The L2 C contains literal masks and runs within 1.1x of the UNROLL
  only C. Eleven slices are in section 7 and nine questions in section 8.

## 1. What exists today

- **Pass order** [src, `terminal/src/Make.hs` 387-503]: Spec, ReprCheck, KnownAlt, ListFuse, Known, Inline, IterState,
  RecAbi, Unbox, LiftConst, Twin, ModelUnpack, Rc, Hoist, RangeGuard, CGen.
- **Known** [src, `Firmiana/Mono/Known.hs`]:
  - It specialises on known *function* arguments (`KFun`, `KFunCap`) and on static lists of up to 8 cells (rule 1b).
  - A literal is classified `KStatic`, but no rule copies a function per literal `Int`. **So specialisation on known
    `Int` arguments (rev 469) does not exist yet.**
  - Budgets: a family of 300 nodes for a specialisation and 200 for an expansion, 32 copies per origin, a program floor
    of 20,000 nodes. A refusal only bumps a counter. Nothing is reported to the user.
- **No constant folding in Mono** [src, grep of Inline, Known and Once]. GCC and Clang fold literal arithmetic. How much
  TinyC folds is [unverified].
- **Top level values** [src, `CGen/Program.hs` 238-243]:
  - Each value is a C function that `fmn_init` calls in program order.
  - Only string literals, nullary constructors and closures without captures are static, at `FMN_IMMORTAL`.
  - Rev 132's "constructor trees are static" [dec 132] is not implemented.
- **LiftConst** [src]: lifts closed, *total and cheap* expressions to top level values. It has a work limit, a 64 KB cap
  and a kernel allow list, and it never lifts a constant holding a Float (rev 775). H22 replaces "total and cheap" with
  "evaluated successfully".
- **Header** [src, `runtime/fmn_rt.h` 47, 69; `fmn_mt_base.h` 38-39, 84]: `{rc:u32, tag:u16, nptr:u8, cls:u8}`.
  - Single thread: `FMN_IMMORTAL = 0x40000000`, and static objects are counted with no branch.
  - MT: the "shared flag" exists as `FMN_SHARED` (bit 31), and `FMN_IMMORTAL = FMN_SHARED | FMN_STICKY`, a count that
    never changes. `FMN_IS_STATIC` tests for it.
  - Static H22 data needs no runtime change.
- **Pragmas:** the compiler reads none [src, grep]. The only reader is the T5 EXPECT sidecar parser
  (`firmiana-tools/t5/src/T5/Expect.hs`). `{-#` lexes as an ordinary block comment [src, `Parse/Space.hs` 132]. What
  elm-format does with it is [unverified].
- **Vectors** [src, `runtime/fmn_vector.h`]:
  - Elements are flat at their natural width, with the data at an 8 byte offset.
  - The pool rounds allocations to 8 bytes. Whether that holds under `FMN_NO_POOL` is [unverified].
  - `unsafeGet`, `unsafeSet`, `Word8.popCount` and `Word64.popCount` exist. `Vector.countBits` (rev 476) does not.
- **C flags** [src, `terminal/src/Native.hs` 52]: `-std=c99 -ffp-contract=off -O2`, with no `-march`. The user's ceiling
  was measured with `-O3 -march=native` [dec 482].

## 2. The evaluator

### 2.1 Values and operations

The values are defined in `Firmiana.Mono.Eval.Value`:

| value | holds | notes |
|---|---|---|
| `VInt Integer` | `Int` and every sized integer | Wrapped to the kernel's width. The width comes from the kernel name or from the class at a cast [unverified: the naming of sized kernels in Mono]. |
| `VFloat Double` | `Float` | `Float32` is rounded at each `Float32` kernel. |
| `VChar Int` | `Char` | |
| `VStr` | `String` | Stored as UTF-16 units, so `String.length` is Elm's. |
| `VCtor name tag [V]` | custom types | Bool is 0 or 1 as in Mono. |
| `VStruct [V]` | records and tuples | |
| `VList [V]` | `List` | |
| `VVec width (Seq V)` | `Vector` | |
| `VClo clone captures args` | closures and partial applications | |

The evaluator covers every `MNode` the specializer makes: literals, `let`, `if`, `case` with every pattern, record access
and update, tuples, lists, constructors, and calls of clones (direct, through known closures, partial application,
over-application).

Kernels come from one table, `Firmiana.Mono.Eval.Kernels`. Each entry copies the *runtime's* semantics, not Haskell's:

- **Int:** 64 bit two's complement wrap after each operation. `//`, `modBy` and `remainderBy` follow the runtime
  kernels, including division by zero [unverified per kernel].
- **Quirks:** the Elm quirks of the decisions file (`truncate`, `round`, Char equality, UTF-16 length) are copied, not
  fixed. Literal chopping happens before Mono [unverified].
- **Float:** `+ - * /`, `sqrt`, comparisons, `toFloat`, `floor`, `ceiling`, `round` and `truncate` are exact in GHC
  `Double`, which does not fuse operations [unverified for GHC's code generator; checked by verify mode]. The
  transcendental functions are excluded, because the runtime uses fdlibm (`runtime/fmn_fdlibm.h`). `String.fromFloat` is
  excluded too: its output must equal JavaScript's. A Float's value is emitted, never its text.
- **String, List, Vector:** the pure kernels of `elm/core` and the overlay. Each kernel enters the table with a test.

Evaluation is **stuck**, and the candidate is abandoned, on:

- `Debug.todo`, or a runtime crash (an index out of range, `modBy 0`);
- `Debug.log`, because output order is observable;
- externs and FFI calls;
- effects, `Lazy` and `Change`;
- any kernel not in the table.

### 2.2 Budgets

| budget | default | switch |
|---|---|---|
| steps per candidate | 100,000 | `FIRMIANA_CTE_STEPS` |
| steps per build | 3,000,000 | `FIRMIANA_CTE_TOTAL` |
| live cells per candidate | 4 M | `FIRMIANA_CTE_CELLS` |
| size of an emitted value, counted as LiftBytes counts | 1 MB | `FIRMIANA_CTE_BYTES` |

The two step budgets are those of CTE-COST (docs/notes/CTE-COST.md); the other figures were proposals that H22-1 was to measure.
A value over a budget is computed at run time.

The interpreter is strict, with a step counter in a `State` monad, so a loop only exhausts its budget and the compile
never hangs. `FIRMIANA_NO_CTE=1` turns the pass off, `FIRMIANA_CTE_STATS=1` prints what was evaluated and each refusal reason,
and `FIRMIANA_CTE_VERIFY=1` is section 3.3.

### 2.3 Candidates, timing, caching

The pass, `Firmiana.Mono.Cte`, runs after ReprCheck and before KnownAlt, so that Known sees the results (the L2 closure
table must be visible to the specialiser).

- **First (H22-1 to H22-3):** every top level `Value` clone except `main`, in initialisation order. A value that reads a
  stuck value is stuck.
- **Then (H22-4):** closed sub-expressions of function bodies, meaning LiftConst's candidates without "cheap and total"
  plus calls whose arguments are all known.
  - A result replaces the expression. A stuck one leaves it alone, since the branch may never be taken. Purity makes
    this sound: a computed result *is* the value.
  - The pass runs again after Known, because specialised copies contain new closed arithmetic.
- A result is used only if it is within the size budget and worth it: it holds a reference, or it removes more than a
  few nodes.

**Caching:** Mono is rebuilt for the whole program on every build [unverified]. A cache in `elm-stuff/firmiana/cte/`, keyed
by a hash of the printed Mono of the candidate and of what it reaches (`Print.renderClone`), is the last slice. It is
built only if H22-1 measures a real cost.

**Soundness:** the risk is a table entry that differs from the runtime, which verify mode catches. Being stuck is always
safe. A crashing constant still crashes at start up [dec 132], because it stays in `fmn_init`.

## 3. Output

### 3.1 Residuals

A result becomes a closed Mono expression built from existing node kinds:

- `MLit`, constructor calls, `MRecord`, `MTuple` and `MList`;
- a `Vector` as a call of a new kernel `Vector.fromStatic`;
- a closure as `MGlobal` of its lifted clone, under `MLetVal`s that bind its captures.

There is no new node kind, so no pass has to learn one, and Known's `KStatic` leaves and rule F see the tables as data.

### 3.2 Static data

A new module, `CGen.StaticData`, emits each value whose body is a closed residual as C objects instead of a `fmn_init`
line. That Rc leaves such a body alone is [unverified].

- **Header:** `{ FMN_IMMORTAL, tag, nptr, 0 }`. The count never reaches zero, in MT (sticky) or single thread builds.
- **Layout:** constructors use the existing layout code. Strings use `staticLiteral`. Lists are static cons cells.
  Vectors are a `fmn_vector` with inline elements and `cap = len`. Closures are a `fmn_clo` with their captured words.
- **Ordering:** objects are emitted in dependency order. There are no cycles, because the language has none.
- **`FMN_DROP_ALL`:** its layout check must skip `FMN_IS_STATIC` objects [unverified].
- **Uniqueness:** a static vector is never unique, so `Vector.set` copies it, as Elm semantics require.
- **Floats:** a residual holding a NaN is refused (`==` has an identity shortcut), and static objects holding Floats are
  never shared, which keeps rev 775. Float literals are emitted as C99 hexadecimal floats, so they are exact.

WASM compiles the same C. wasm32's 4 byte pointers are already handled [src]. JS works on the Opt graph
[src, `docs/JS-FEATURES-DESIGN.md`], and its top level values keep being evaluated at load, as in Elm, so its output is
equal by construction.

### 3.3 Verify mode

`FIRMIANA_CTE_VERIFY=1` keeps each static value's original initialiser as well. `fmn_init` compares the two with the `==`
helper, or with `Debug.toString` text for functions, and aborts with the value's name on a difference.

The gate step `cte` runs `consts`, `consts64`, `liftconst` and a new `firmiana-tests/cte/` set in verify mode. The set covers
every kernel in the table, the quirks, wrap at every width, NaN, and empty and large vectors. The step also compares
output with H22 on against `FIRMIANA_NO_CTE=1`, and against Elm's golden output for Elm programs.

## 4. Guaranteed specialisation

### 4.1 Why

Roc variant B passes literal masks to one function from four arms. The optimiser did not specialise it, and nothing said
so. It ran like the closure version (under 1.25 cycles per cull), against 1.0 for literal masks [dec 480]. H16's budget
of 300 nodes would refuse an eight way unrolled body just as silently. A heuristic cannot know that this copy is the point
of the program (rev 481).

### 4.2 Meaning of `SPECIALIZE f p1 ... pk`

- **Copies:**
  - A call of `f` whose arguments at `p1 ... pk` are compile time known becomes a call of a copy with those values
    substituted. "Known" means a literal, a residual, or something H22-4 can evaluate.
  - There is one copy per distinct tuple, memoised like Known's `sSpec`.
  - The copies ignore Known's budgets up to a cap of 256 per pragma (`FIRMIANA_SPEC_CAP`).
  - They use Known's copy kit and scope checker.
- **Literal masks:** after substitution, H22-4 evaluates the copy's closed arithmetic, so the masks are literals in Mono.
  TinyC and `-O0` get them too.
- **Capture sealing:** a closure value whose clone belongs to an `f` with the pragma, and whose captures for the named
  parameters are known, points to a copy with those captures substituted, which has no captures. This covers the original
  Roc program's table of 32 closures built by `map`, where there is no direct call to specialise.
- **Recursion:** for a self-recursive `f` whose named parameter is also known at the recursive call (`step n (k + 1)`),
  the copies call each other until one takes no recursive branch. The cap bounds this. Inline then merges the chain of
  copies, each called once [unverified that Inline or the C compiler merges a chain of 64]. This is how the 64 statements
  of the dense kernel are written without macros.
- **Diagnostics:** a warning with the source region, through `Reporting.note` as GuiAllow does, for:
  - a call whose named argument is not known (for example "the argument `n` of `cull8` at line L is not known at compile
    time; this call uses the general copy");
  - the cap being reached;
  - an unknown function or parameter;
  - an `f` that is never specialised.

  `FIRMIANA_SPEC_STRICT=1` makes these warnings errors for gates.

### 4.3 Syntax (the user decides)

| | form | for | against |
|---|---|---|---|
| A | `{-# SPECIALIZE cull8 n #-}`, top level, own line | precise diagnostics; Haskell-like | long with many parameters |
| B | `{-# SPECIALIZE cull8 #-}`: every known parameter | short | copies on incidental literals (a `0` start), so code grows unasked |
| C | `{-# INLINE cull8 #-}` | familiar | no closure tables, no recursion, inlines where one copy per value would do |
| D | `-- @specialize n` | survives any formatter | invisible to tools, no closing mark |

**Recommendation: A.** It names its function, so its place does not matter if a formatter moves it. It names the
parameters, so reordering them gives a diagnostic instead of a silent change. B's form can be added later as a shorthand.

**Parsing:** a pre-scan of the source in a new module `Parse/Pragma.hs`. It reads `{-#` at column 1 and skips nested
comments and strings. Elm's parser is untouched, so compatibility holds by construction. The pragmas reach Mono through
the Facts channel (`Facts.takeAll`) [src for the channel; adding a table is unverified]. Unknown pragma words warn, so
EXPECT and later pragmas can share the syntax.

## 5. L2, L3 and SIMD

### 5.1 L2

Written like the C: `cull8 n buf bp s0` derives its masks from `n`, and a `case` on the four reachable values of
`(i & 3) << 3` calls it. Only `SPECIALIZE cull8 n` is needed. The body tests `r < lmt` once per step and uses `unsafeGet`
and `unsafeSet`.

Written like the original Roc: a top level `Vector.fromList (List.map unroll (List.range 0 31))`. This needs H22 and
capture sealing.

Rev 484's filtering means only the reachable cases are generated. In Firmiana the program states them, and H22 makes a
computed filter free.

HOIST-1 lifts the uniqueness test. RangeGuard covers only range loops with a literal step [src, `RangeClaim`], not this
`r += bp` loop (question 6).

The masks must be C literals or locals, not fields read in the loop, because byte stores may alias them and force
reloads [dec 481]. Sealing removes the closure environment, and acceptance checks the generated C.

### 5.2 L3 and width views (rev 483 OPEN)

**(a′) consuming cast, recommended:** `Vector.toWord64s : Vector Word8 -> Vector Word64` and
`Vector.fromWord64s : Int -> Vector Word64 -> Vector Word8` (the `Int` is the byte length).

- A unique argument is changed in place (`esize`, `len`, descriptor). A shared one is copied.
- Consuming the argument makes language level aliasing impossible. The uniqueness test is the ordinary one, which HOIST-1
  can lift.
- `toWord64s` zeroes the padding of the last word, so that the word view never shows allocator garbage.
- The byte order is little endian. All current targets (x86-64, arm64, wasm32) are little endian.

The other options of rev 483:

- **(b) scoped `withWord64 f`:** a higher order kernel that Known sees through less well. It must also define what
  happens when `f` changes the length.
- **(c) byte lanes on `Word64`:** loses L2's `or byte [mem], imm8`, since x86 has no 64 bit immediate OR [dec 483].

**C aliasing:** within one function, the buffer is reached through `uint8_t *` (which may alias anything) and through
`uint64_t *`. Bytes stored and then read as words is the doubtful case under C99's effective type rule [unverified
reading]. The cast is therefore an opaque runtime call (`fmn_vector_cast`, not inlined), which acts as a barrier between
the phases. The alternative is the global `-fno-strict-aliasing`. A test at `-O3` with GCC and Clang covers it. The
user's C had this bug and fixed it by allocating as words [dec 484].

**`Vector.countBits : Vector a -> Int`** (rev 476): 64 bits at a time with `__builtin_popcountll`, a portable fallback
for TinyC, and the last word masked. H22-8 makes the padding guarantee explicit in `fmn_vector_new`, rounding the data to
8 bytes in every allocation mode.

**Dense kernel:**

- `SPECIALIZE dense n`, plus a recursive `denseStep n k` with `SPECIALIZE denseStep n k`.
- Per step of `r`: 64 ORs at word offsets `(k * db) >> 6` with masks `1 << ((k * db) & 63)`, all literal per copy. The C
  compiler merges the ORs to the same word, as it does with the macros [dec 482].
- Copies only for the 30 odd primes from 3 to 127 (rev 484).
- An alignment loop first, which tests its bound (so there is no 16 KB minimum), and a scalar tail last.

### 5.3 SIMD

The culling loop (`p[r] |= m; r += bp`) has a variable stride and stores that may collide, so GCC and Clang do not
vectorise it, and a scatter would not pay before AVX-512 [unverified]. Vectorisable shapes are unit stride `uint64_t`
loops with no carried dependence and a trip count known at entry:

- an OR of a repeating pattern for the smallest primes;
- `countBits`;
- the clear.

GCC 12 and later vectorise at `-O2` with the very cheap cost model, and Clang does too [unverified for the installed
versions]. Without `-march` there is no AVX2.

**Plan (H22-10, measure only):**

1. Write a unit stride pattern OR loop in Firmiana over `Vector Word64`, with one bounds test.
2. Read `-fopt-info-vec` and `-Rpass=loop-vectorize` at `-O2` and at `-O3 -march=native`.
3. Report cycles per word for the hand C, the Firmiana C at both flag sets, and wasm32 with `-msimd128`.
4. Name what blocks vectorisation: reloading `FMN_VECTOR(v)->data`, the length test, or the uniqueness test.
5. Propose a CGen change only for a blocker that is found. The likely one is hoisting the data pointer into a `restrict`
   local [unverified].

## 6. Acceptance

**Program:** `firmiana-tests/bench/primesbench/`, written new. It is odds only, takes the size and repetitions from the
command line, and keeps the fill and count outside the timed loop [dec 475].

| level | what |
|---|---|
| L0 | plain `Vector.set` |
| L1 | the eight way kernel with masks as parameters and no pragma: what the heuristics give |
| L2 | L1 plus `SPECIALIZE` |
| L3 | L2 plus dense culling for `bp <= 129` |

Each level prints the prime count. The count is checked against a plain sieve at 1, 2, 3, 4, 5, 7, 9, 16, 33 and 64 KB,
the sizes that exposed the Roc tail bug [dec 480].

**Criteria:**

1. The C of the L2 copies has the masks as integer literals in the ORs, and no closure or struct field read in the loop.
   A script checks the functions named by the pragma.
2. L2 runs within 1.1x of the UNROLL only C (about 1.0 cycle per cull), at 16 KB with 100,000 loops and at 256 KB with
   5,000 loops, with GCC and with Clang.
   - Both sides are built by one command with `-O3 -march=native -ffp-contract=off`, and the Firmiana side is emitted with
     `--output=x.c`.
   - The UNROLL only reference is a copy of the user's C with the dense threshold changed, made in scratch space, never
     in the repository (question 5).
3. L3 is measured against the full C (0.30 to 0.47 cycles per cull [dec 482]). The first aim is 1.5x [dec 482] and the
   goal is 1.1x.
4. No other gate output changes, and `cte` passes.

**Gate steps:**

| step | checks |
|---|---|
| `pragma` | scanner tests and diagnostic texts |
| `cte` | section 3.3 |
| `primesbench` | counts, the C literal check, builds with GCC, Clang, TinyC and wasm32 |
| timing | BENCH-0's `benchtime` |

`benchtime` is not in `gates.sh` at e1eb9dce [src] (question 7). `affected.map` maps `Firmiana/Mono/Cte*`,
`Firmiana/Mono/Eval*`, `Parse/Pragma.hs` and `CGen/StaticData.hs` to the first three steps.

**Runs:** each slice commits and queues `nq/submit.sh h22-N <worktree> <commit> build affected` without waiting. Timing
is its own job, `nq/submit.sh h22-bench <worktree> <commit> benchtime`, which runs when the machine is quiet. Results go
to `bench/results/<job>/`.

## 7. Slices (in order)

Each slice has its own worktree, and new logic goes in new modules. **Opus** marks the soundness critical slices, where a
fault gives wrong output.

| # | slice | files | test | risk | model |
|---|---|---|---|---|---|
| H22-0 | pragma pre-scan, Facts table, unknown-name warnings | new `Parse/Pragma.hs`; hooks in `Compile.hs` and Facts | scanner unit tests; `bin/elm0193` compiles each test file | low | Sonnet |
| H22-1 | evaluator core: values, Int and sized ints, Char, structures, case, calls, closures; Basics, Bitwise and sized kernels; budgets; dry run only | new `Firmiana/Mono/Eval.hs`, `Eval/Value.hs`, `Eval/Kernels.hs` | evaluate `consts*` values, compare with run output | kernels must equal the runtime | **Opus** |
| H22-2 | residuals, `Cte.hs`, static C data, verify mode | new `Cte.hs`, `CGen/StaticData.hs`; hooks in `Make.hs` and `CGen/Program.hs` | `cte` (verify, on/off, `FMN_DROP_ALL`, MT, wasm32) | layout and rc of statics | **Opus** |
| H22-3 | String, List, Vector and exact Float kernels | `Eval/Kernels.hs`, `firmiana-tests/cte/` | a verify test per kernel; NaN, -0 | Float, quirks | Sonnet, Opus review |
| H22-4 | closed sub-expressions in bodies; second run after Known | `Cte.hs`, `Make.hs` | `cte` plus full gates; C differs only where expected | build time | Sonnet |
| H22-5 | `SPECIALIZE` copies, cap, memo, warnings | new `Firmiana/Mono/SpecPragma.hs`, called from Known | small programs; `FIRMIANA_KNOWN_CHECK=1` on all gates | copy kit with values | **Opus** |
| H22-6 | capture sealing | `SpecPragma.hs`, `Cte.hs` | L2 table version, C literal check | low | Sonnet |
| H22-7 | recursive unrolling, Inline merges the chain | `SpecPragma.hs`, a rule in Inline | `denseStep` gives one body; cap warning | code size | Sonnet |
| H22-8 | `toWord64s` and `fromWord64s`, padding, `countBits`; JS kernels | `overlay/Vector.elm`, `runtime/fmn_vector.h`, JS vector kernel | sanitizers; unique and shared; odd lengths | in-place change | Sonnet, Opus review |
| H22-9 | PrimesBench L0 to L3, gate step, timing cases | `firmiana-tests/bench/primesbench/`, `gates.sh`, `affected.map` | section 6 | none | Sonnet |
| H22-10 | SIMD measurement and report | `docs/notes/H22-SIMD.md` | section 5.3 | none | Sonnet |
| H22-11 | evaluation cache, only if needed | `Cte.hs` | a rebuild gives identical C and evaluates nothing | stale cache | Sonnet |

H22-0, H22-1 and H22-8 are independent of each other. The others follow the order of the table.

- L2 needs H22-0, H22-1, H22-2 and H22-5.
- The table version of L2 also needs H22-4 and H22-6.
- L3 needs H22-7 and H22-8.

## 8. Questions for the user

1. **Pragma syntax:** form A (recommended), or B, C or D?
2. **When a pragma cannot apply:** a warning (recommended, with `FIRMIANA_SPEC_STRICT=1` for gates), or an error? The rev
   469 rule "never a compile error" was written for the evaluator, not for the pragma.
3. **Width views:** the consuming cast (a′, recommended), or the scoped `withWord64` (b) that the planning chat leaned
   towards [dec 483]?
4. **Budget defaults:** 10^7 steps per value, 10^8 per build, 1 MB per value. Should they be environment variables or
   `fmn make` flags? (Now environment variables; the step defaults are 100,000 and 3,000,000, section 2.2.)
5. **L2 reference:** may a session make the UNROLL only copy of your C in its scratch space, or will you supply one?
6. **Strided loops:** a RangeGuard style single bound test for `r += bp` loops, as a separate item after H22?
7. **Timing harness:** merge BENCH-0's harness into `ficus` before H22-9, or let H22-9 carry its own timing script?
8. **JS:** keep load time evaluation for JS (recommended), or someday emit evaluator results as literals?
9. **Schedule:** H22 waits for the self-hosting fixed point [dec 1552]. May H22-0 and H22-1, which change no output,
   start before it?
