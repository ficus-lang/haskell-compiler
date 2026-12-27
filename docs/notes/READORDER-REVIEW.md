# Review of READ-ORDER, VEC-REC and NEST-1 (REV-2)

`perf/nest1` 5ba440dda, `bin/elmficNEST1`, 27 December 2026. Programs: `firmiana-tests/readorder-review`.

**Verdict: sound, but not ready to merge: two kinds of ordinary programs are not compiled.** No program printed something else, used freed
memory or leaked. Both findings are `ReadOrderCheck` refusing a right result; no wrong code gets out.

**Both are repaired** on `perf/nest1` (`bin/elmficNEST1b`), in the checker alone. The programs are now cases in `src`, gate step `readorderrev`.

## Findings

**1. High: a moved read in a moved read** (`src/Another.fmn`, `AnotherLet.fmn`). Elm programs too (`Array`, `.elm`); `.c`, `.wasm`
and executables, not `.js`:

    { done = Vector.push x m.done
    , log = Vector.push "step" m.log
    , turns = if Vector.length m.log > 3 then Vector.length m.done else m.turns
    }

    rc check: Another.step: read order: _ro1 has another moved read in it

`length m.log` becomes `_ro0`; then the whole `if`, with `_ro0` in it, is moved for `m.done`. The checker forbids that; neither
`ReadOrder.move` (`whole`) nor `NestRead.move` (`movable`) asks. **Already in `elmficINTEG36`** (tried again: it
refuses `Another`), INTEG37e, CS9 and VECREC: INTEG-37 did not introduce it.
`AnotherLet`: by NEST-1's rule 2 alone. Way round: `FIRMIANA_NO_READORDER=1`.
Repaired: the checker accepts an earlier moved read in a read, and these shapes stay in place. The reads go back from the last to the first;
one that names itself or a later read is refused. Each step is the identity of one `let`: total, used once where it is always evaluated, no name
bound again. Two new faults in rcfaults: a read that reads itself, and a later read in front of the one it reads.

**2. High: a second name in the new program only** (`src/Unread.fmn`). New in NEST-1, rule 2; no vector is needed:

    apply msg m = case msg of
        Note _ -> m
        Add k -> { m | count = m.count + k }

    step m = let n = apply (Note m.name) m in ( n, m.count )

    rc check: Unread.step: read order: with the reads put back it is not the program that was given

`apply` is inlined: `let n = MSeq m.name m`. The rule drops the evaluation, `let n = m` is left, and `oneName` removes that name from the new
program; in the old one it sees no second name, because `same` applies `evaluated` only afterwards. Way round: `FIRMIANA_NO_LETREAD=1`.
Repaired: `normal` does both in both programs, from the inside out, since either can bring out the other.

## Is the weaker comparison an identity?

Yes. `evaluated`: a variable or a path is a load that cannot fail, log or loop. `oneName`: its conditions (neither name bound again, no
capture, the same class) make it a plain substitution. But the two do not commute: finding 2. `normal` fixes their order.

## Attacked without a finding

- Reads next to `Debug.log`, `Debug.todo`, long loops and logged top level values: the lines, and where a crash ends them, are Elm's.
- Second names, record patterns, helpers inlined in each other, extensible and polymorphic records, captures, paths out of branches.
- Older owners in lists, Dicts, Maybes, closures, partial applications and messages, printed after the updates.
- Takes: another index, a changed index, paths without the update, one vector twice, vectors in vectors.
- Records of 1 to 34 fields in vectors with every field class, sized numbers, `==` on them; get, set, update, push, swap, map, fold.
- Ports and Tasks that hold an older model; 18 processes on shared records, 0 to 16 workers, thread sanitizer: 90 runs.
- Seven update shapes of 1,000 steps: never more copies than without the passes, up to 110 times fewer.

Builds: gcc and clang -O2, ASan + UBSan, `FMN_DROP_ALL`, `FMN_CHECK`, WASM, each switch off, all off, `--no-rc`.
Generator (`fuzz.py`): 243 modules (12 functions each) in 39 minutes gave no wrong output; finding 1 in 3 of them, finding 2 in 1.

## What no checker proves

- `RecCopy`, `ColdStore`, and the C of a take (the test for one owner, the hole): only tests.
- That the unchanged clones are unchanged, and that a changed one keeps its ownership fields: only bodies are compared.
- That the kernels in `harmless` are total, and that top level values are ready (true: they are initialised at the start).

## What to repeat

| changed | run |
|---|---|
| `ReadOrder*`, `NestRead`, an inliner | `fuzz.py`, 200 seeds; `run.py` |
| `TakeSet`, `TakeCheck`, take in `CGen.Expr` | `run.py --only Take,Fields,Owners --wasm`, `threads.sh` |
| `RecCopy`, `ColdStore` | `run.py --only Fields,Sized --wasm` |

`fuzz.py --refuse` only asks whether programs are compiled: about 35 seeds a minute; both findings are of that kind.
After the repairs: seeds 1 to 410, no program refused (302 and 363 are not Elm: a shadowed name).
