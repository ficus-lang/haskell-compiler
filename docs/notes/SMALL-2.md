# SMALL-2: gcc 16.2.1 and comparisons of a NaN

Branch fix/small2 from fix/small1 715190c9c, 27 Dec 2026. Bug report: `docs/gcc-bug/nan-relation.c` and `nan-relation.txt`.

## The fault
On the false edge of `a < b` gcc registers the relation `a >= b`, also when an operand may be a NaN (tree level: evrp, dom, jump
threading; from -O1). Later comparisons are folded with these relations. Three ways to a wrong result:
1. `!(a >= b)` and `!(a <= b)` give `a < b` and `a > b`: "undefined", and the next comparison of a and b is folded either way.
2. `!(a < b)` and `a != b` give `a > b`.
3. Through a third value: `!(a < c)` and `!(c < b)` with c a NaN give `a >= b`, though a and b are ordinary numbers.

The third needs only `<`, so it is in any range check. No `==` is needed for the first or the third.

## Forms that were tried
Generated C, 60 functions a file, each with several comparisons of a, b and c; gcc -O2 against -O0, files with a wrong function:

| form | files wrong |
|---|---|
| plain `==`, the rest as in SMALL-1 | 20 of 20 |
| `(a <= b) & (a >= b)` for `==` (-O1, -O2, -O3) | 24 of 60 |
| the same, no `==` in the source at all | 23 of 40 |
| plain, -fno-thread-jumps | 4 of 20 |
| plain, -fno-trapping-math | 32 of 40 |
| operand hidden in `<=`, `>`, `==`, compare; `<` and `>=` plain | 9 of 45 (no `==` in the source) |
| operand hidden in every comparison | 0 of 205 (-O1, -O2, -O3, with literals, without `==`) |
| only comparisons with a literal, plain | 0 of 60 (-O1, -O2, -O3) |

## The repair
`FMN_F_HIDE(a)` (runtime/fmn_num.h) is an empty `__asm__` that gives gcc a copy of one operand whose origin it cannot see; every
comparison of two Floats goes through `fmn_f_lt/le/gt/ge/eq/cmp`, so no two comparisons have a pair of values in common, nor a chain.
gcc only: clang and TinyC are right without it. It covers Float32, records, tuples, custom types, List, Dict, Vector and Json equality
(`eqExpr` for class CF64), Vector sort, and the browser diff. A comparison with a literal stays plain: gcc keeps the range of the
variable there, which knows the NaN, and no relation of two values; none of 60 files failed, nor of 80 that mix both kinds.
C of the user's own shims (FFI) is not protected.

## Cost
Instructions against elmficSMALL1 (gcc -O2): n-body, spectral-norm and their Vector versions unchanged (below 0.001%), mandelbrot +0.02%;
the self-hosted compiler (gcc -O1) on a program of 16 modules 4.822 G before and after, the same C written; its executable has the same size.

## Tests
- `firmiana-tests/floatcmp/run.py`: generated modules against Elm 0.19.3. 300 modules (seeds 0 to 299), gcc -O2, gcc -O3, clang -O2: 900
  checks, 0 failed. Gate step `floatcmp`: 20 modules, of which elmficSMALL1 compiles 14 wrongly.
- `runtime/test_runtime.c`: nan_order and nan_third.

## A difference from Elm that was found and left
Elm writes `x == 0` as `!x`, so `NaN == 0` is True in Elm (and `NaN /= 0` False), but `NaN == 0.0` is False. Firmiana gives False for both.
The generator writes `0.0` with `==` and `/=`. To be decided.
