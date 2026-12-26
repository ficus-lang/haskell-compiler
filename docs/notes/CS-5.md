# CS-5: the passes on closures and borrowing do their fixed work once (slices 5 and 6 of COMPILE-SPEED)

The C stays byte identical. No decision of a pass changes; what a pass found again and again is found once.

## Slice 5: `captures`, `newCaps`, `outOfCycle`

1. **`captures` once per program.** Inlining, the known-function pass, the RC checks and C generation each made the table of captured
   variables for every definition or check they looked at. Each now makes it once for the program it has.
2. **`newCaps`** (`Firmiana.Mono.Known`) reads each new body once, for the variables used and bound in it, and then grows the captures of the
   new closures until nothing is added.
3. **`outOfCycle`** (`Firmiana.Mono.InlineScope`): the table without the admitted functions of a cycle is made once per cycle, not once per
   function in it.

## Slice 6: the borrow inference

The inference is a fixed point: the only thing that changes between its rounds is which parameters are owned. What does not depend on it
is now found before the first round, in a form that a round can ask:

| module | what is found once |
|---|---|
| `BorrowUses` | the variables an expression consumes always, and those it consumes when a named parameter is owned |
| `BorrowFacts` | per function: those uses, and the parts of parameters that the hybrid, projection and handed-on rules ask about |
| `BorrowPath` | the paths through a body, for the path rule |
| `BorrowFlow` | live and free variables along a body, for the calls that pass a borrowed value on (`BorrowCalls`) |

A round visits only the functions that read a parameter that has changed (`readersOf`). The set of recursive constructors is made
once; it was a scan of all types at each pattern.

A new rule: put what does not depend on ownership in `factsOf`, and let the round read it. The answer to a rule may only change from
"borrowed" to "owned" when more parameters are owned, or the fixed point depends on the order.

## Measurements

25 Dec 2026, kernel 7.3.11, the compiler's own source to C, `FIRMIANA_TIMINGS=1`, means of 2, serial. Haskell: `+RTS -xn -A16m -M9g`;
self-hosted: clang -O2. Before is integ/dec36 608a06ee3; both sides compile the source of this branch, and give the same C.

| | wall | CPU | peak | RC insertion | borrow inference in it | inline | known functions |
|---|---|---|---|---|---|---|---|
| Haskell before | 84.2 s | 97.9 s | 2.25 GB | 16.5 s | 12.8 s | 5.8 s | 5.3 s |
| Haskell after | 71.1 s | 83.6 s | 2.43 GB | 8.6 s | 4.8 s | 2.0 s | 5.5 s |
| self-hosted before | 79.1 s | 77.0 s | 0.88 GB | 23.1 s | 18.7 s | 4.3 s | 6.8 s |
| self-hosted after | 60.3 s | 58.7 s | 0.88 GB | 9.7 s | 5.4 s | 1.7 s | 5.4 s |

The Haskell peak is 0.2 GB higher with FIRMIANA_TIMINGS=1 (not measured without it).

Test programs: 673 compiles give the same C, `.mono` and `.types` (with `--no-rc` and `--target=wasm` among them), 356 are refused by both;
one refused program differs in its progress line only (the known race of the printer thread).

What is left is flat: in a sampled profile of the self-hosted compiler no single function of these passes has a repeat worth a change.
The largest rows now are C generation (18 s, 11 s) and the front end.
