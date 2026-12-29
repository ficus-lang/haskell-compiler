# CTE-COST: compile time evaluation costs little when it gains nothing (28 Dec 2026, for INTEG-40)

## The problem

In `bench/gourdon` CountPrimes to C, `Sieve.Presieve.make` ran into the budget of a value (1,000,000 steps) and was thrown
away: the pass was more than half of the build. Development builds do not run the pass.

## Steps (elmficINTEG39, the old budgets, `FIRMIANA_CTE_STATS=1`)

| programs | values used | most steps in one used value | steps of values thrown away |
|---|---|---|---|
| `firmiana-tests/cte` (33 builds) | 408 | 36,009 (`C08Static.long`) | 4.9 M, the tests of the limits |
| acceptance suite (16) | 12 | 31 | about 2 k |
| `bench/clbg` (12) | 7 | 2,834 | 327 |
| `bench/morphic` (16) | 4 | 1,290 | about 2 k |
| `bench/gourdon` (4) | 14 | 292 | 2.0 M, `Presieve.make` (two programs) |
| the compiler's own source | 671 | 26,527 (`Parse.String.string_fsm`) | 1.2 M |

The own source (the `fix/tooling-rename` translation) throws away 572 k steps on the size of new strings, 508 k on the cell
budget (`JsVector.vectorRow`) and 97 k on closures; at most 507,956 in one value.

## Decisions

- **100,000 steps a value (was 1,000,000) and 3,000,000 a build (was 10,000,000).** A value over a budget is computed at
  run time, so the program's output is the same. No value that was used in the programs above is lost. The largest build,
  the own source, takes 972 k steps in all.
- A program with a constant that needs more steps now computes it at run time; `FIRMIANA_CTE_STEPS` raises the budget.
- `C03Data` raises it to 1,000,000 (`sumLoop` takes 550,008). `C04Stuck` raises it to 300,000: every reason is still
  reached, in 1.58 M steps; at 1,000,000 it would need 4.36 M, over the budget of the build.
- **A cheaper step (4ae80f913):** a profile showed kernel names compared as strings before the arguments were looked at.
  String equality was 33% of the whole CountPrimes build, now 15%. The evaluator's results are unchanged.

## CountPrimes to C, user-space instructions (two runs each)

| compiler | pass off | with the pass | the pass's share |
|---|---|---|---|
| elmficINTEG39 (before) | 5.06 G | 11.74 G | 57% |
| this branch (after) | 4.99 G | 5.34 G | 6.5% |

The C with the pass is byte identical before and after.

## Checks

- The 82 builds of the table with the new budgets, against elmficINTEG39: the C is identical in all. (`C03Data` and `C04Stuck`
  were compiled from their sources as they were: the added lines move the line numbers in comments of the C.) The used
  values and the residuals are the same. Only values that are thrown away stop earlier or for another reason.
- Gate step `cte`: passed (33 programs, 506 values compared; static data: 433 residuals; 0 failed).
- The self-hosted compiler (`fixedpoint`, `devself`) and the identity steps: the night job, not yet run.

## Left

The other costs of a step (kernel dispatch by name, the environment as a `Map` of names) are not changed: that would be
work on the evaluator's design.
