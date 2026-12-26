# PERF-big: canonicalization was quadratic in the size of a module

Finding: docs/type-issues/UPSTREAM-2.md (generator and timing: tests/types/upstream2/perf/run.py; pmarreck `8af45b1e`).

## Phase and cause

One module, N annotated top level functions with a let, a lambda and a case each. Cuts by a late error: a parse error costs 0.9 s
at N = 4000, a NAMING ERROR (stops after canonicalization) costs the whole 6.3 s, type checking costs about nothing; the same time for
`--output=/dev/null`, `.js`, `.c`, and for `.fmn` against `.elm`. So the phase is Canonicalize (elm0193 spends 2.4 s there too).

`Canonicalize.Environment.addLocals` merged the new names with the map of ALL variables in scope (`Map.mergeA` with `mapMissing` on
the scope side, which rebuilds the whole map). Every let, lambda, case branch and argument list therefore cost O(top level names):
quadratic, and the rebuilt maps made memory quadratic too (4.6 GB at N = 4000). Elm 0.19.3 has the same function; the Firmiana Result
(first order, T5-A1) made its rebuild about 2.5 times dearer.

## Fix

`Canonicalize.Environment.AddLocals.insertLocals`: the shadowing check looks only at the names that are already in scope
(`Map.intersectionWithKey`, errors accumulate in key order as before), the new entries are put in front with `Map.union`
(O(k log n) for k new names, the scope's map is shared). Same errors in the same order (a program with five SHADOWING errors:
output byte equal to elmficINTEG12), same JavaScript and C (N = 1000: byte equal).

## Times (this machine, other sessions running; best of one)

| N | JS before | JS after | C before | C after |
|---|---|---|---|---|
| 2000 | 1.8 s | 0.8 s | 2.4 s | 1.4 s |
| 4000 | 6.4 s, 4.6 GB | 1.0 s, 0.9 GB | 7.1 s, 4.4 GB | 2.0 s, 1.4 GB |
| 6000 | 37 s, 9.0 GB (near the 6 GB heap limit: GC bound) | 1.4 s, 1.2 GB | 35 s, 7.2 GB | 2.6 s, 1.4 GB |
| 8000 | 32 s, 8.9 GB | 1.5 s, 1.2 GB | | 3.1 s, 1.5 GB |
| 16000 | | 2.1 s, 1.4 GB | | 5.8 s, 2.0 GB |

elm0193 at N = 4000: 2.4 s, 2.2 GB. The remaining C cost grows linearly (the Mono passes).

## Gate

Step `bigmod` (firmiana-tests/bigmod/run.py): N = 4000, `.elm` and `.fmn`, JavaScript and C; at most 4.0 s (JS) / 5.0 s (C), 2.5 GB, and
time(4000) at most 3 times time(1000). The reasons for the bounds are in the file's docstring (unfixed: 6.4 s / 7.1 s / 4.6 GB / ratio 7.5;
fixed: 1.0 s / 2.0 s / 1.4 GB / ratio 1.6).
