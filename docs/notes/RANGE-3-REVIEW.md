# RANGE-3: soundness review

Review of feat/range3 3d93b3ea (binary elmficRANGE3), 12 Dec 2026, branch review/range3. Tests: `ficus-tests/range3r`. No compiler or runtime
file was changed.

**Verdict: sound. Nothing must be fixed before a merge.** No program, random or written for the purpose, made the fast loop F read or write outside
a vector, or differ from the original loop in output, exit, counts or objects left alive. Two things should be fixed (S1, S2); neither is a
fault in today's code.

## Must fix

None.

## Should fix

**S1. The checker and the C generator each have their own list of tail positions.** (by reading only)
`RangeGuardCheck.tails` must name every position from which `CGen.Functions.genRet` writes a jump to the loop's head. Today the two agree (`MIf`,
`MCase`, `MLetVal`, `MSeq`, `MDup`, `MDrop`, `MUnpack`, `MSpec`, `MFreeTok`). If `genRet` learns a tenth (`MReuse`, `MOwn`), `claimErrors` does
not see the new jump: neither "the state goes on as (k - 1, x + step, False)" nor "the vector keeps its length" is proved for it, and F is wrong
without a message. The reverse (a tail only the checker knows) is harmless. `HoistCheck` (`exits`, `walk`) has the same list a third time.
Remedy: one exported function used by all three, or an error in `genRet` when it writes a jump whose arguments are not among `selfTailCalls`.

**S2. One `swap` that cannot be proved costs the other vectors their guard.** (`C16OneRefused`, function `lost`; speed only)
`RangeGuard` looks at each index of `swap i (n - i) w` alone and claims w for the index i; the checker wants both, finds "a claimed vector is in no
claimed test" and refuses the whole claim, also for a v whose `get i v` is provable. The counter is `range-guard-refused-check`, of which the design
note says "not seen". Remedy: in `decide`, take a vector as a root only when every index of the test is the element plus a literal.

## Notes

- **N1. A merge with the T1c branches has a silent trap.** `G` is built by position (`CGen/Program.hs`, `g0`); RANGE-3 appends `gFast`, T1c-2 appends
  `gMt`, both `Bool`, and both lines conflict. In the wrong order it compiles, and a program gets the wrong runtime text. Right: fields `gFast`, `gMt`
  and `.. Nothing False mt`. The other conflict (`Expr.hs`) is `checkedIndex` kept, with T1c's `MtMode.rcIsOne mtOn t`.
- **N2. Stack.** Where the C compiler makes no sibling call, a guarded loop has two frames. Measured with `C17CallBack` (a body that calls back into
  the function of the loop) and gcc -O0: 704 bytes per level against 384. At -O2 the entry is inlined.
- **N3. Refused although it would be safe** (by design, documented): a Word64 element of 2^63 or more whose index comes back into range through an
  offset. The condition is otherwise exact (section 4): it refuses no other loop whose indices are all in range.
- **N4.** A body that is recursive through a named function never gets a guard, because its lambda is not inlined (`C08Recursion`). Recursion through
  a function argument does (`C17CallBack`), and frames of F and of the slow loop mix without harm.

## 1. The proof

`claimErrors` proves from the body alone: the state is taken apart once; every jump passes (k - 1, x + step, False); the step is the literal, or an
unchanged parameter that the condition compares; every claimed index is x plus its literal; every claimed vector comes back at its own place with its
length; every removed test, and every jump, stands behind the exit test; step, type and offsets are in their limits. `fastBody` takes out exactly the
tests for which `provedTest`/`provedUpdate` hold, and `walk` visits each of them (it goes through all `children`), so nothing is removed unvisited.
It always runs: `Make` sends every counted program through `RcCheck.rcCheck`, and the C generator uses the checked clones unchanged.

Names: a claim cannot be circular (a name is looked through only if all its binders are equal `let`s, and scopes nest), parameters and the state's names
are bound once, captured variables are excluded. A vector known under two names is no risk, because a length belongs to a value and not to a name.

Assumed, not checked by it:

| assumption | why it holds | where it would break |
|---|---|---|
| `tails` = the jumps of `genRet` | read, equal today | S1 |
| a length is below 2^62 | `len` counts elements that are in memory, at least 1 byte each (an empty record too; `fic_vector_new` aborts on size 0) | a vector without storage |
| `add`, `sub` wrap, `toInt` keeps the value, an element is kept in normal form | `FIC_ADD64`/`FIC_SUB64` go through uint64_t; test of section 4 | - |
| a claimed parameter is a vector when the condition reads its length | it is in a claimed test of the typed body | a parameter passed as a dummy |
| evaluation order: the condition is first, before `fic_vector_own` | `genFunctionAs`; `own` keeps the length | - |
| no update kernel changes a length except `push`, `slice`, `append` | read in `fic_vector.h`; the checker lists only `set`, `swap` and their unsafe forms | a new kernel added to that list |
| two names of the IR are two names in C; `rg_x` is no local | locals have the prefix `v_` | - |
| no loop with `ucDispatch` | refused by the pass, not by the checker; F would only leave for the unique clone | - |

## 2. The length of a claimed vector

Read, and run in `C02SameVector` (one vector as both parameters), `C03Captured` (held by closures, closures stored in the vector that is written),
`C04ValueUses` (a value computed from the whole vector, a slice and a push of it), `C05Nested` (vectors in vectors; a tree whose new element holds the
vector that is being written), `C15Capacity` (room behind the end, a cut in place). The value is computed before the count is tested; a shared vector
takes `fic_vector_set`/`fic_vector_swap`, which keep the length; the drop of an old element cannot reach the vector, as that would need a second
count. `slice` is the only update that shortens in place, and it ends the claim.

## 3. Hoist together with F

The condition is computed before `fic_vector_own`, F does its own `own`, the slow loop is not entered: one copy of a shared vector, as before (equal
`vec_copy`). `uniqueExpr` can only gain by a removed branch, and `HoistCheck` runs again on the program with F. @OWN@
Early exit: `C06EarlyExit`; a panic in the third turn: `C07Panic`, same output and exit.

## 4. The condition

- `model.c`: 7 and 8 bit Int, elements of 4 to 8 bits, signed and unsigned, every step, length, offset, start and count, one and two vectors: 3.7 * 10^9
  states; no term overflows, the condition is true exactly when all indices are in range.
- `cond.py`: the conditions that the compiler writes, cut out of its C, against 128 bit arithmetic: Int, Int64, Int32, Int8, Word8, Word32, Word64, 33
  steps up to +-(2^63 - 1), offsets to +-2^31, counts and starts at the ends of Int, lengths to 2^62 - 1. UBSan: 0 reports. @COND@

## 5. Programs

`run.py`: guard on against off, gcc with ASan + UBSan + FIC_CHECK + FIC_DROP_ALL (equal FIC_STATS), clang with ASan + UBSan without FIC_CHECK, gcc -O2 and
-O3 -march=native, clang -O2, `--no-rc`; `--rc` elsewhere. @RUNS@
`--weaken` makes each condition one element too generous: every sanitized and plain build then fails, so the tests do see a wrong guard.
TinyC: 4 programs, output equal to gcc.

`mt/run.py`, FIC_WORKERS=4: this branch has no workers (T1c-1 only), so it ran with a throw-away merge of 3d93b3ea and fix/t1c4-kill 9c312a16 (not
committed). 12 domains, one shared and one own vector each: 156 runs with 0, 1 and 4 workers, gcc -O2, ASan + UBSan + FIC_CHECK and
ThreadSanitizer: 0 differences, 0 reports. Run it again after the real merge.

## 6. WASM

`len`, the state and every literal are 64 bit (`int64_t`) on wasm32 too; only the address of an element is 32 bit, and it is computed from an index that
has passed. `cond.py --wasm` (wasi-sdk, wasmtime): @WASM@
