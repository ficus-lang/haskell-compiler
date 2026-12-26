# T5-A6: small-stack survey of the Haskell compiler

2026-12-08. Branch `survey/t5-a6`, source = `ficus` d37efa64. Measurement only; no compiler change.

## Method

- Binary `bin/elmficA6`: release flags, which already include `-rtsopts`. `firmiana-tools/t5a6/mkwrap.sh` makes
  `elmficA6-k256k`, a `BIN` for nq that sets `GHCRTS=-K256k` for our compiler only (not `elm0193`) and logs each stderr.
- Gates: nq job `t5a6-k256k`. Failing inputs were then re-measured one at a time (powers of two, from 256k).
- Deep inputs: `deep.py` (generated programs, JS and C output, two or three sizes).
- Attribution: not `+RTS -xc`. A `-g` build (same optimisation, so same depth) under `gdb`, stopped at `throwToSelf`;
  `ovfstack.py` lists the return frames (`walk.sh`). At 256k this shows the first phase to overflow; at half the least
  `-K` it shows the phase that sets the minimum.
- Parser alone: `parseonly.sh` appends a syntax error, so the compile stops after parsing; compared with `elm0193`.
- All sizes are GHC stack, not C stack. `-ki256k` is built in, so nothing below 256k can be seen.

## Gate steps

| step | result at -K256k | stack the step needs |
|---|---|---|
| examples | pass, 314 ok | 256k |
| suite | pass; it does not run the compiler (no `--firmiana-cmd`) | not measured |
| lib-rcsan | pass | 256k |
| pkgfix | pass, 33/0 | 256k |
| types | pass | 256k |
| jsc | 4 c-refused (`f32print-1..4`) | 512k (measured on `f32print-1`) |
| elmdiff | **reported pass, wrongly**: 17 compiler runs overflowed | 1m |

elmdiff: 7 packages (check and docs) and 3 builds of `elm-compiler-in-elm`. Least `-K` with fresh dependencies:
elm-emoji 512k; elm-simple-icons, elm-email-parser, elm-formula, elm-review-html-to-elm and the two lue-bird packages
1m. Most of these are one vendored module, `Unicode` of elm-review. The app builds name the same module (their least
`-K` was not measured).

**1m is enough for every input of these gates**, so no second full job was run.

## Spots

Classes: **a** depth grows with the length of something flat in the source (T4); **b** bounded by nesting (T3);
**c** library or kernel. "lazy" = a chain of unevaluated thunks, forced all at once.

| module:function (line) | trigger | class | recommendation |
|---|---|---|---|
| `Parse.Primitives:oneOf`, `oneOfWithFallback` (217, 247) | root of all parser rows: they wait for the alternative's result, which holds the rest of the loop | c | T4: add a `loop` combinator in the kernel |
| `Parse.Expression:chompExprEnd` (280-312) | `+`, `++`, `::`, `\|>`, `<\|` chains | a | T4 |
| `Parse.Expression:chompListEnd` (122) | list items | a | T4 |
| `Parse.Expression:chompLetDefs` (493) | definitions of one `let` | a | T4 |
| `Parse.Expression:chompCaseEnd` (459) | `case` branches | a | T4 |
| `Parse.Expression:chompIfEnd` (375) | `else if` chains | a | T4 |
| `Parse.Module:chompDecls` (219) | top-level definitions | a | T4 |
| `Parse.Declaration:chompVariants` (271) | constructors of a type | a | T4 |
| `Parse.Type:expression` (102-116) | `->` chains | a | T4 |
| `Parse.Expression:list`, `tuple`, `term` and the `let`/`case`/`if` bodies | parentheses, nested lists, lambdas, `let`, `if` | b | T3 |
| `Type.Unify:merge` (225): `min rank1 rank2` stored unevaluated | list literals, operator chains, many-constructor `case` | a, lazy | force the rank (one line) |
| `Type.Dump:nodeLine` (416): lazy `_seen = Set.insert ..` | any large module, C output; `jsc` f32print | a, lazy | force the field |
| `Optimize.Names:register*` (74-96): lazy `deps` set | large list or tuple data (`Unicode`, `Emojis`) | a, lazy | force the set |
| `Type.Solve:solve` (333) | one level per top-level definition (elm-simple-icons) | a | T4: explicit work list |
| `Type.Constrain.Pattern:add` (108) | `a :: b :: c :: ..` pattern | b | T3 |
| `Firmiana.Mono.Inline:inlineDef`, `rw` (229, 474) | `>>` chains, sequential `let` | b (see below) | T3 |
| `Firmiana.Mono.Free:captures` (60) | sequential `let` | b | T3 |
| `Firmiana.Mono.Rc.Walk:callArgs`, `withCall` (205-228); `Rc.Top:rcDef` (63) | `\|>`, `++` chains, nested `let` | b | T3 |
| `Firmiana.Mono.CGen.Expr:atomsTo`, `kernelCall` (191, 889) | `+` chains, nested parentheses | b | T3 |

The lazy spots are attributed by the walker, except `Unify:merge`: its frames show only `Ord Int min`, and the line is
read from the source. In a strict translation the three lazy chains do not arise.

Backend "b" rows: they recurse over the tree, but a flat chain (`+`, `|>`, `::`, a long `let`) makes a tree as deep as
it is long. Measured need is at most about 1 kB a level (8,000-term `+`: 8m for C). Class them as T3 unless generated code with
such chains must compile in a fixed stack.

No recursion inside `containers` or `binary` set a depth. `containers` appears only as the work inside thunk chains.

## Deep inputs (least -K, C output / JS output)

| input | sizes n | n small | 4n | 16n |
|---|---|---|---|---|
| list literal | 2,500 / 10,000 / 40,000 | 256k / 256k | 1m / 512k | 4m / 2m |
| `::` chain | 2,500 / 10,000 / 40,000 | 512k / 512k | 2m / 2m | heap / 8m |
| `\|>` chain | 500 / 2,000 / 8,000 | 256k / 256k | 512k / 256k | 2m / 2m |
| `<\|` chain | 500 / 2,000 / 8,000 | 256k / 256k | 512k / 256k | 2m / 2m |
| `>>` chain | 500 / 2,000 / 8,000 | 256k / 256k | 1m / 256k | mem/time / 2m |
| `+` chain | 500 / 2,000 / 8,000 | 512k / 256k | 2m / 256k | 8m / 2m |
| `++` chain | 500 / 2,000 / 8,000 | 256k / 256k | 512k / 256k | 2m / 2m |
| `case` on Int | 500 / 2,000 / 8,000 | 256k / 256k | 256k / 256k | heap / 512k |
| `case` on String | 500 / 2,000 / 8,000 | 256k / 256k | 256k / 256k | heap / 512k |
| `case` on constructors | 500 / 2,000 / 8,000 | 256k / 256k | 256k / 256k | 1m / 512k |
| nested `let` | 200 / 800 / 3,200 | 256k / 256k | 256k / 256k | 2m / 1m |
| one `let`, many defs | 500 / 2,000 / 8,000 | 256k / 256k | 1m / 256k | mem/time / 1m |
| `else if` chain | 500 / 2,000 / 8,000 | 256k / 256k | 512k / 256k | heap / 1m |
| nested `if` | 200 / 800 / 3,200 | 256k / 256k | 256k / 256k | 1m / 1m |
| nested `case` | 200 / 800 / 3,200 | 256k / 256k | 256k / 256k | heap / 1m |
| nested parentheses | 200 / 800 / 3,200 | 256k / 256k | 1m / 512k | 4m / 2m |
| nested application | 200 / 800 / 3,200 | 256k / 256k | 512k / 512k | 2m / 2m |
| nested list | 100 / 400 / 1,600 | 256k / 256k | 256k / 256k | bug / 1m |
| nested lambdas | 100 / 400 / 1,600 | 256k / 256k | 256k / 256k | 1m / 1m |
| top-level defs, each calls the next | 500 / 2,000 / 8,000 | 256k / 256k | 1m / 256k | 4m / mem/time |
| top-level defs, each calls the previous | 500 / 2,000 / 8,000 | 256k / 256k | 1m / 256k | 4m / mem/time |
| one mutually recursive group | 300 / 1,200 / 4,800 | 256k / 256k | 1m / 256k | mem/time / 1m |
| independent top-level defs | 500 / 2,000 / 8,000 | 256k / 256k | 512k / 512k | 2m / 2m |
| function arguments | 200 / 800 / 3,200 | 256k / 256k | bug / 256k | bug / 256k |
| arrows in a type | 200 / 800 / 3,200 | 256k / 256k | bug / 256k | bug / 512k |
| `::` pattern | 200 / 800 / 3,200 | 256k / 256k | 256k / 256k | heap / 512k |

`heap`: the 4 GB heap cap was reached; `mem/time`: killed at 6 GB or after 200 s; `bug`: the internal error below.
In these cells the least `-K` is not known.

Flat at 256k at every size: long string (1.6 MB), long comment, 3,200-field record, chain of 800 modules.
From the task's list: the 10,000-element list needs 1m (C) / 512k (JS); 2,000-branch `case` needs 256k.

## Parser alone, current compiler against elm0193

| input | elmficA6 | elm0193 |
|---|---|---|
| 8,000-term `+` | 2m | 256k |
| 3,200 nested parentheses | 2m | 256k |
| 10,000-element `::` chain | 2m | 256k |
| 8,000-branch `else if` | 1m | 256k |
| 40,000-element list; 8,000 `let` defs, branches or constructors; 3,200 arrows or nested `let` | 512k | 256k |

The first-order parser (T5-A1p, 382f49f7) holds a GHC stack frame for each loop turn; upstream's continuation parser
held none. Translated to Firmiana as it is, the parser would use C stack in proportion to file length.

## Recommendation

1. **T4, parser first:** the `loop` combinator and the eight loop sites above, before the Parser pilot (design row T4
   names `chompWhile` and `many`; the operator, list, definition, branch and declaration loops need it too). Other
   `chomp*` loops in `Parse.*` (tuples, records, arguments, patterns, imports) were not tested at length: check each when
   converting.
2. **Three strictness fixes now, in Haskell** (`Unify:merge`, `Dump:nodeLine`, `Names`): small, and expected (not
   tested) to bring `jsc` and most of the corpus overflows down.
3. **`Solve:solve`:** make the per-definition recursion a work list (T4).
4. **T3 for the rest:** nesting walkers stay recursive. Then gate the compiler at `-K1m` or lower, with `deep.py` inputs
   as the T3 depth cases.

## Found on the way (not stack, not fixed)

1. **The elmdiff gate misses crashes.** One compiler overflowing gives `CRASH_OR_TIMEOUT_DIFF`; `elmdiff.py` exits 0
   and the step greps only `VERDICT_DIFF` and prints the last 4 lines. Confirmed on `vjousse/elm-emoji` alone.
   Correction: the `summary` step already counted these as DIFF, so a job with `summary` would have failed; the survey
   job did not include it. Fixed on `fix/elmdiff-crash`.
2. **C backend internal error** `instance of .. does not match its scheme .. shapes differ: error against error`:
   a function of 800 arguments (200 works), the same with its annotation, and a list nested 1,600 deep (400 works).
3. **C backend memory and time:** 8,000-branch `case` (Int, String) and `else if`, 3,200 nested `case`, and a
   3,200-element `::` pattern pass 4 GB of heap; JS output of the same inputs succeeds. 8,000-link `>>` and 8,000-def
   `let` exceed 6 GB or 200 s.
4. **Large definition chains:** 8,000 top-level definitions that call each other in turn reach about 6 GB for JS output
   (killed at the cap in one run, finished in another). Not compared with `elm0193`.

## Reproducing

```
sh firmiana-tools/t5a6/mkwrap.sh 256k $PWD/../bin/elmficA6 $CLAUDE_CODE_TMPDIR/t5a6/ovf
python3 firmiana-tools/t5a6/deep.py --elm ../bin/elmficA6 --elm-home H --work W --scale 1,4,16
cabal -j1 build exe:fmn --builddir=dist-newstyle/g --disable-executable-stripping --ghc-options="-g2 -fexpose-internal-symbols"
sh firmiana-tools/t5a6/walk.sh GBIN ../elm-home-difftest OUT LABEL PROJECT make src/Main.elm --output=x.c
```
