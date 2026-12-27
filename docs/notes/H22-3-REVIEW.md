# H22-3 review: String, Vector and Float kernels, static vectors

Branch review/h22-3 from 62d23ed39, binary `bin/elmficH22S3`; nothing of feat/h22-3 is changed. **Verdict: merge after repairs 1 and 2.**
No memory error was found.
Programs: `firmiana-tests/cte/review/` (`run.py`, `cases/`, `oneliners.py`, `twins.py`, `gen.py`).

## Findings

**1. High: `>` and `>=` with a NaN and a literal operand give the wrong Bool.** `cases/R02Nan`.
With `nan = sqrt -1`, `[ nan > 1, nan >= 1, 1 > nan ]` is `[True,True,True]` when evaluated; Elm 0.19.3 and `FIRMIANA_NO_CTE=1` give
`[False,False,False]`. Elm uses the plain operator when an operand is a literal and `_Utils_cmp` otherwise (`CGen/Expr.hs:1187`);
`Eval/Kernels.hs:229-230` always does the second. Through a helper `greater a b = a > b` the evaluator is right.
Repair: take C's operator when an argument node is a number literal, or be stuck on a NaN in `>` and `>=`.

**2. High: the C of some programs does not compile.** `cases/R10Build`, `oneliners.py` (7 of 34 one line values).
`squares = Vector.initialize 3 (\i -> i * i)` in a worker without another function value: "implicit declaration of `fmn_ap1`". The
folded value no longer calls `initializeHelp`, which stays in the C uncalled; `CGen/Program.hs:200` emits the closure runtime by a list
of words that lacks `fmn_ap`. Also `Vector.map`, `filter`, `foldl`, `indexedMap`. **`Maybe.map` and `List.indexedMap` fail in the
base too** (`elmficINTEG37`): the fault is H22-2's, H22-3 widens it.
Repair: add `fmn_ap` to the list.

**3. Low: a crash is lost.** `cases/R09Capacity`. `Vector.withCapacity 4611686018427387904` aborts at run time and is an empty vector
when evaluated (`Eval/Vectors.hs:34`). Repair, if wanted: stuck above some capacity.

## Attacked without a finding

gcc, clang, ASan+UBSan with FMN_CHECK and FMN_DROP_ALL, verify mode; `--no-rc` and WASM except for threads.
- **Static vectors** (R05, R08, R11): all sized integers, Bool, Char, enums, `()`, `{}`, erased types, structs with and without references,
  three levels of vectors, empty ones; set, swap, push, append, slice, sort, owning loops; `Vector.Words` at lengths 0 to 17; functions with
  `FIRMIANA_CTE_CLOSURES=1`.
- **Threads** (R07): eight processes on four workers read, send and update static vectors; ThreadSanitizer and early sticky counts clean.
- **Text** (G1, three seeds): slices at every index from -7 to 7, halves of pairs, NUL, all white space and look-alikes, toInt limits;
  letters outside ASCII stay stuck.
- **Float** (G2, three seeds; R04): rounding at 2^52 and 2^63, saturation, -0, subnormals, printing, negative constants after a minus.
- **Order** (R01, R02): Word64 inside tuples and lists stays stuck; sorts and compound `==` with a NaN too.
- **Effects** (R03, R06): Debug.log, Debug.todo, stack overflow and `modBy 0` in values read only in branches not taken: neither lost nor
  repeated.
- **Twins**: all 44 functions of Text and Real, 7661 calls, `runghc` against the compiled twin: equal.

Not done: a self-hosted compiler evaluating these programs.

## Beside the review

gcc 16.2.1 `-O2` compiles `!(a < b || a == b)` beside `b < a` wrongly for a NaN (`gcc16-nan.c`; `-O1` and clang are right), with or
without the evaluator.
