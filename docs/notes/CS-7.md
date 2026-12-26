# CS-7: numbering per function, and Haskell threads

26 Dec 2026, perf/cs7 on integ/dec37b d86807156. Steps 1 and 2 of the order in FREEZE.md. Without freeze: the workers share one program in
one heap, so this is for the compiler built by GHC. The self-hosted, tcc and WASM builds use the plain loop and write the same C.

## Step 1: names without a program-wide counter

| C name | before | now |
|---|---|---|
| temporaries (`tail12`), split variables (`v__sp3_1`) | counted through the program | from 0 in each function |
| counted variables (`v_rc_7`) | counted through the program | from 0 in each function, three digits (`v_rc_007`) |
| string literals, generated helpers (`fmn_slit40`, `fmn_eq_2`) | counted in order of use | 64-bit FNV-1a hash of the content (`Firmiana.Mono.CGen.StableName`) |

- Two contents with one hash stop the compiler ("have the same C name"). `FIRMIANA_SHORT_NAMES=1` provokes it for the test.
- Dead variables are dropped in the order of their names, so the names are padded: `rc_10` must not come before `rc_9`.
- Inside the compiler a counted variable is now called `rc^007`, which no program can write. Before, a program with own variables `rc_0`
  and `rc_1` was refused by RcCheck; this bug was also in the compiler before CS-7. Test: `workers/src/Names.fmn`.
- The C of the compiler's own source is 6% smaller (100.3 to 94.3 MB): shorter numbers.
- The numbering of the token pass (`_tkN`, reuse tokens to callees) is still one counter: the pass is sequential.

Old and new C are compared after renaming by `firmiana-tests/cnames.py`: each of these names, on both sides, becomes the number of its
first appearance (in its function, or in the program for literals and helpers). The identity gates use it.
`bench/outliers3/hand-edit.py` edits one recorded C text by its old numbers and does not fit new C.

## Step 2: workers

`ThreadSafe.Workers.mapParts whole f list` cuts the list into parts, evaluates `f` of each part completely in a worker and returns the results
in the order of the list. How many parts there are depends on the number of workers, so callers join results in a way that is the same for
every cut. A failing part ends the call with its exception; of several, the first in the list, as in a loop.

| Pass | Unit | Join |
|---|---|---|
| count insertion (`Rc.Top`) | function | order of the list |
| checkers (`RcCheck`) | function, for each of the four checks | messages in the old order |
| C generation (`CGen.Program`) | prototype, closure, function, value; string literals | `absorb`: text in order, tables as unions |

- Default: 8 workers, or the number of processors when that is lower. `FIRMIANA_WORKERS=N` sets it; `Nr` (a test) starts each part when the one after it has ended.
- Sequential as before: borrow inference, the passes from the token pass to the stride guards, and with `FIRMIANA_ALLOC_SITES` the C generation.
- `FIRMIANA_TIMINGS=1` shows the parts of the C generation (rows `gen:`).
- A new field of the generator's state `G` that a function fills must be added to `empty` and `absorb`.
- Found on the way: the layouts of a program were found by `List.nub`, three times over; now once and by a set (about 1.0 to 0.4 s on the own source).

## Measured

Ryzen 7840HS (8 cores), `+RTS -xn -A16m -M9g`, the compiler's own source to C, medians of three rounds in turn with the compiler before
CS-7 (elmficINTEG37e).

| | before | CS-7, 8 workers |
|---|---|---|
| wall | 76.9 s | 56.9 s |
| CPU | 90.8 s | 88.7 s |
| peak | 2.47 GB | 2.47 GB |
| C generation | 18.3 s | 6.5 s |
| RC insertion with reuse (5.2 s of it borrow inference, sequential) | 9.4 s | 6.9 s |
| checkers | 3.0 s | 2.0 s |

- Workers: 1 69.2 s, 2 61.6 s, 16 56.2 s (12% more CPU). One worker is faster than before because of the layouts.
- With the runtime settings a user gets (no `+RTS`): 66.0 to 52.5 s; peak 3.1 GB both.
- What is left in C generation: 4.4 s in the workers (14.3 s with one) and 2.0 s in one thread. The garbage
  collector runs in one thread (14 s of the compile); its parallel mode gained nothing here (58.9 against 59.7 s).
- Small programs, medians of 15: 05-jsondec 0.69 s both, `firmiana-tests/devbuild` 1.34 to 1.15 s.
- Self-hosted compiler: 52 to 54 s (56 s before), peak 0.90 GB as before, C generation 9.5 to 7.1 s; the same C as the Haskell compiler.

## Tests

Binary: elmficCS7 (4a09d3e9d; later commits change only this note and `cnames.py`). Reference: elmficINTEG37e.

- Old against new C after renaming (`firmiana-tests/cnames.py`), over the suite, the examples and the test and bench
  programs, native, WASM and JS: 977 the same, 65 refused by both with the same message, no difference.
  The compiler's own source: 2,380,080 lines the same.
- Workers 1, 2, 8, 16 and reversed (`16r`, `1r`): one hash for the own source, also from the self-hosted compiler;
  the programs above with 1 and `16r`: byte identical to the default.
- `firmiana-tests/workers` (gate step `workers`): errors, order and names; 129 checks, 0 failed.
- Gate steps passed: workers, csplit, devbuild, tcc, dx0, a3b-identity, iterbid, itereid, e1p-identity, t1a, t1c2, t1c3,
  rcfaults, hoist1, inlineq. fbip, readorder, rangeguard and strideguard finished with 0 failures; the run was stopped
  after them, before `gates.sh` printed their verdict lines.
- Not run by hand: every other step, among them suite, types, lib-rcsan, typed, elmdiff and fixedpoint. They are in the
  night queue's job `cs7` (all steps the branch affects).
