# Review of the closure and result passes (REV-1)

CR-1 to CR-4 and KNOWN-CLO in ficus d86807156, elmficINTEG37e, 27 December 2026. Nothing is repaired. Programs:
`firmiana-tests/clo-review`.

**Verdict: sound; repair finding 1 before a release.** No program printed something else, used freed memory, leaked, or
copied a vector more often than without the passes.

## Findings

**1. High: a correct program is not compiled** (`findings/Const.elm`; `.c` and `.wasm`). A function used as a closure whose result comes as
slots, with a branch that gives back a constant:

    none = Just [ 1 ]
    next n = if n > 5 then none else if n > 1 then Just [ n, n ] else Nothing

    rc check: slots: Main.next~unbox$lift: it returns slots of another type

CR-3 makes that branch `unflat none`; LiftConst makes a top level value of it, without a result type (`LiftConst.hs:294-296`), and
the check compares result types (`UnboxClosureCheck.hs:225-230`). No wrong code gets out. The same in
elmficINTEG36, elmficHead, elmficCS9, elmficVECREC, elmficNEST1. Way round: `FIRMIANA_NO_LIFT=1`. Repair: LiftConst leaves calls of
`unflat` alone.

**2. Medium: tail calls through function values need more stack** (`findings/Deep.elm`). In continuation passing with a result of more than
16 bytes, 16 M steps fill the 1 GB stack; with `FIRMIANA_NO_CLOSLOTS=1` they finish. Bytes a step, heap included:

| result | gcc, on / off | clang, on / off |
|---|--:|--:|
| 24 bytes | 104 / 56 | 120 / 24 |
| 16 bytes (`Maybe Int`) | 24 / 56 | 40 / 25 |

The tested call puts the slots in a variable (`CGen/ClosureRet.hs:152`) and `returned` copies them (`CGen/ClosureSlots.hs:70`), so the C
compiler cannot make a jump of the call. Repair: in tail position,
`return fnr(..)` inside the test.

**3. Low: `FIRMIANA_NO_INLINEMATCH=1` does not compile some programs** (`findings/Switch.elm`: "reference pattern variable of a struct
field"). The switch also turns off a repair that rule 2 needs without InlineMatch (`UnboxCapture.hs:73`). Defaults are not affected.

**4. Low: code growth.** `onceLimit` (200 nodes) counts the references to a lambda, not the branches it is copied to
(`InlineMatch.hs:211`, `324`). A lambda of about 100 nodes given to a function with 30 branches is copied 30 times: C from 132 to 213 KB. Nesting
does not multiply it.

## Attacked without a finding

The reference is Elm 0.19.3, except for loops that carry closures, which Elm itself gets wrong; there it is the C without Known.

- **Typed entries** (`Typed`, `Wide`, `PortClo`, `Self`): typed and general entry of one closure; partial and over-application, 10
  parameters; closures in records, lists, JSON decoders, tasks, ports.
- **Slots** (`Slots`, `Wide`): several constructors, nested and recursive types, 8 and 9 words, two types with the same constructor
  names, results kept and taken apart, given on at another type argument.
- **InlineMatch** (`Inline`, `Unused`): order of `Debug.log`, unused arguments of every class, names bound twice; by hand,
  `Debug.todo` before and after the call.
- **Captures** (`Caps`, `Self`): used twice, stored, captured again, by itself, a second owner, branches without a use, closures that
  change places.
- **Threads** (`threads.sh`): 18 processes, closures shared and sent, 0 to 16 workers, ThreadSanitizer.
- **Copies** (`copies.sh`): nine loops over a Vector, and the last 60 random modules.
- **Random programs** (`fuzz.py`): about 110 modules of 14 functions each: only 1 and 3.

Builds: gcc and clang, ASan + UBSan, FMN_DROP_ALL, FMN_CHECK; each switch alone and all together. Not run: TinyC, WASM, the
compiler's own source.

## What no checker proves

1. InlineMatch, Known and KnownCaps run before the counts: RcCheck proves the counts of their result, not that it means the same (names,
   order, lineage, changed classes).
2. CR-1's typed entries: `slotsCheck` covers custom types only, and the casts hide a wrong `rsig` from the C compiler.
3. The generated C of `boxEntry`, `testedCall`, `returned` and the `_own` entries, which free the closure before the twin runs.
4. At a match, `slotsCheck` compares constructor names and tags, not the classes of the fields.
5. Stack use, copies, code size.

## If these modules change

- Any: `run.py` (3 minutes) and `fuzz.py --seeds 1-40`.
- `CGen/Closure*`, Twin or the MT runtime: `threads.sh`.
- KnownCaps, Unbox*: `copies.sh`.
- LiftConst, UnboxClosureCheck, `returned`: `run.py --only findings`.

## Repairs (CLO-FIX1, 27 December 2026, branch fix/clo1)

**Finding 1.** LiftConst does not lift an expression that ends in a call of `unflat` (`givesSlots`); the cell that is its argument may still be
lifted. The same refusal cannot come back elsewhere: only LiftConst makes values after Unbox, which makes the `unflat` calls. The compile
time evaluator runs before Unbox, on top level values. A constant in a record or a tuple is a cell or a field; slots are never stored there, and
the check refuses it if they were (`src/Consts.elm`).

**Finding 2.** `return fnr(..)` alone was not enough: neither gcc nor clang makes a jump of a call whose struct comes back in memory (more than
16 bytes); Deep stayed at 104 bytes a step with gcc. Such results are now written to a place that the caller gives (`CGen/ClosureTail.hs`): the
typed entries, and the functions that they call or that end in such calls, have a last parameter `T *fmn_out`. Results up to 16 bytes are returned
as before, inside the test. Bytes a step, heap included (the closures are 24):

| result | gcc, before / now | clang, before / now |
|---|--:|--:|
| 24 bytes | 104 / 24 | 120 / 24 |
| 16 bytes | 24 / 24 | 40 / 40 |

The closure is still dropped after the call, which then is no jump, when something else holds it too, when it has no `ownr` (it captures
nothing, or has no twin), and when the call only borrows it from a variable that is dropped afterwards. An entry whose function borrows an argument
drops that after its call. WebAssembly has no tail calls: Deep reaches 5,000 steps there, before not.

Cycles (instructions), elmficCLOFIX1 against elmficINTEG37e, user mode, median of 3 on a busy machine, one code layout; outputs equal:

| program | gcc | clang |
|---|--:|--:|
| calc | -33% (-14%) | -26% (-17%) |
| unify | -22% (-10%) | -16% (-9%) |
| parse_json | -30% (-10%) | -26% (-13%) |

The cause was not measured. The C of calc is 2.5% larger. With `FIRMIANA_NO_CLORET=1` the C is that of before (21 compiles).

**Finding 3.** The repair in UnboxCapture is also on when results are slots, so the switch compiles. **Finding 4** waits until after the beta.

`firmiana-tests/clo-review/run.py` is the gate step `clorev`.
