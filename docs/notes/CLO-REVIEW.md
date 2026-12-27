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
compiler cannot make a jump of the call. Elm itself overflows much earlier. Repair: in tail position,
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
- **Random programs** (`fuzz.py`): about 110 modules of 14 functions each; they found 1 and 3, nothing else.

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
