# INLINE-1: String.map without calls and counts; `static inline` on struct functions measured again

Branch `perf/inline1` from `integ/dec38` 377471ef7, 27 December 2026. Bench requests 13 and 14 (part 4 of `bench/notes/PERF-OUTLIERS.md`).
Gate step `constlet`; timing `bench/inline1/time.sh`.

## Request 14, built

`String.map lookUp line`, where `lookUp` reads a table of the top level, called `lookUp` for every letter and counted the table up and down there.

1. **No count for a variable that only names a top level value** (`Firmiana.Mono.Rc.ConstLet`; `FIRMIANA_NO_CONSTLET=1`: off). The inliner makes
   `let v = table in ..` of a constant argument. The program keeps such a value alive as long as it runs, so `v` is now borrowed, like a
   captured variable: reading it counts nothing, a use that consumes it takes a count there. A `let` whose variable has no use left goes.
   The rule holds everywhere, not only in functions of `String.map`.
   `RcCheck` finds these variables by itself: a `let` of a bare top level value is a view that nothing may consume. New faults `eN`: a use
   without its count, a drop. A read of such a variable behind the use that consumes it is correct now, so it is no `qN` fault any more.
2. **`static inline` for the functions that `String.map` calls directly** (`Firmiana.Mono.CGen.MapInline`; `FIRMIANA_NO_MAPINLINE=1`: off, and off in a
   development build). `fmn_us_map_fn` has three calls of its function, so GCC -O2 inlined only tiny ones. GCC's limits still decide.

A function with captured variables, or one that comes in as a parameter, still goes through its closure.

With both switches the C of the test `Constlet.fmn` is that of 377471ef7. One thread, `bench/perf4` sizes, gcc -O2, G instructions before and after:

| program | instructions | |
|---|---|---|
| reverse-complement | 3.370, 2.821 | 0.837 |
| map-table (repro) | 17.60, 8.80 | 0.500 |
| calc, calc-adapted, deriv, parse_json, text_stats, unify, pagesieve | C changed | 1.000 |
| the other 22 of the 30 | same C | |

Which part does it, reverse-complement: without the counts alone 0.837 (the function is then small enough for GCC), `inline` alone 0.910. Cycles: see
the job `inline1-time`; the first two layouts gave 0.80 (gcc) and 0.95 (clang) for reverse-complement, 0.33 and 0.48 for map-table.

### Identity steps: the intended differences

Rules on against rules off, the same compiler, each step's own switches; listed in `firmiana-tests/identity-expect.txt`.

| step | programs |
|---|---|
| iterbid, itereid (both labels; `--no-rc` there means no flag) | by ConstLet: mandel, arr, indirectjson, indirectregex, dbg, parse, regexex; by MapInline: str; by both: wordfreq, constlet |
| a3b-identity, e1p-identity | mandel (`--rc`), wordfreq (both modes; `--no-rc` only the word `inline`) |
| t1a, t1c2 | e2review/R10Zone (`--rc`), ConstLet |
| dx0 | none |

The a3b-identity and e1p-identity lines follow from the programs that these steps share with itereid. The job `inline1` runs all of them against the
build of `integ/dec38` (`bench/inline1/identity.sh`): against the merge base with `ficus` INTEG-38's own differences would show too.

## Request 13, measured again, not built

Rule a (`static inline` on every function with a struct argument or result, for gcc) on the C of INTEG-38, after CLO-FIX1. Relative to today; cycles:
median of 6 layouts, 3 runs. The machine was busy: provisional.

| program | instructions | cycles | text | gcc time |
|---|---|---|---|---|
| calc | 0.911 | 0.959 | 1.131 | 1.08 |
| calc-adapted | 0.779 | 0.824 | 1.140 | 1.09 |
| parse_json | 1.010 | **1.027** | 1.047 | 1.05 |
| parse_json-adapted | 0.965 | 0.970 | 1.055 | 1.15 |
| unify | 1.003 | 0.982 | 1.118 | 1.13 |
| the other 25 | 0.990 (lisp) to 1.001 | not separated from noise | 1.000 to 1.024 | |

Mean of the cycles over the 30 programs, the other 25 counted as 1: 0.991 (0.961 before CLO-FIX1). With at most 12 statements (rule c): 1.018, 0.938, 1.000, 0.946,
1.031 for the five. The spreads (4 to 51%) are larger than most of these gains; calc-adapted is the only clear one. The self-hosted compiler was
not measured again (before: text +4%, gcc time +9%).
The words cannot be written as plain `inline` in a divided program (CS-2): `Split` copies every function marked `inline` into each file that uses it.
A macro that `Items` does not take for `inline` would be needed.
