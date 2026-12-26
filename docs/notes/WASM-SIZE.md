# WASM-SIZE: why the site's WebAssembly is 4.4 times Elm's JavaScript, and what cuts it

19 Dec 2026. Branch `measure/wasm-size` from `integ/dec23` 8bfe4cf4. Measurement only: no compiler change, no compiler
build. Compiler: `bin/elmficINTEG23`; wasi-sdk 34 (clang 23.1); binaryen `wasm-opt` 123 (from emsdk). Sizes are bytes;
gz is `gzip -9`, br is `brotli -q 11`.

## Summary

- The largest cause is the allocator. `fmn_alloc` is `always_inline`, and its copies are **half of the code section**
  (1.34 of 2.68 MB). Making it a real function takes the site's module from 2.84 to 1.54 MB, gz 387 to 291 KB.
- The second is copies of code. `Parser.Advanced` is 42 % of the code by itself: one parser lambda has 110 copies. They
  come from the Known pass (a combinator is copied for each call site with its known function arguments substituted),
  and `entry`/`entry_own` compile the same body twice.
- Third, `-O2` is the wrong level for a page: `-Oz` alone gives gz -23 %.
- Best combination for a page (no compiler change): `-Oz`, allocator out of line, `wasm-opt -Oz` without its memory
  packing pass, shim without comments and indentation:

| wasm + mjs | raw | gz | br |
|---|--:|--:|--:|
| site today | 2,921,967 | 410,355 | 242,527 |
| site, best | 1,012,153 | 244,583 | 169,731 |
| site, Elm `main.js` | 591,906 | 92,907 | 74,640 |
| bounce today | 660,117 | 151,870 | 115,473 |
| bounce, best | 334,229 | 105,720 | 85,261 |
| bounce, Elm | 237,253 | 43,863 | 37,087 |

  Site gz: 4.4 times Elm before, 2.6 times after. Run time on the wasm-bench compute programs: 1.11 times (wasmtime),
  1.15 (node), worst 1.66 (BinaryTrees, node).
- A part of it costs nothing measurable: allocator *refill* out of line plus `wasm-opt -Oz` (no packing): site wasm
  1,577,696 / 301,613 / 191,987, time 0.99 / 0.99.
- Reference counting out of line is **not** worth it (time 1.4 to 1.6 for a further gz -9 %).

## Method

- The command was taken from `terminal/src/Wasm.hs` and confirmed with a `clang` wrapper in a stand-in
  `WASI_SDK_PATH` that logs its arguments. One clang call, one translation unit (`main.mjs.reactor.c` includes the
  program's C): `--target=wasm32-wasip1 -std=c99 -ffp-contract=off -O2 -fno-jump-tables -DFMN_NO_BIG_STACK
  -mexec-model=reactor -Wl,--stack-first -Wl,-z,stack-size=8388608 -Wl,--max-memory=4294967296 -Wl,--strip-all -lm`.
- The site was built from a copy. The module is byte-identical to `website/build-wasm/main.wasm`.
- Breakdown: `-Wl,--Map` (link map) and `llvm-dwarfdump --debug-line` on a `-gline-tables-only` link whose code section
  has the same size. `wasm-objdump` and `twiggy` are not installed. Script: `firmiana-tools/wasm/size/attrib.py`. Package,
  module and source function come from the `/* cN package:Module.name */` comment above each definition in the C.
- Trials: `firmiana-tools/wasm/size/trials.py` (sizes) and `speed.py` (13 wasm-bench programs, wasmtime and node, best of 5,
  variants taking turns, output checked against the golden files); variants are in `variants.py`.

## Breakdown of the site's module (today)

Sections: code 2,672,362, data 165,321, everything else about 7,000. `main.mjs` (the JS shim) is 76,994 raw / 23,319 gz /
20,795 br, the same text for every program; it is 23 KB of the 410 KB.

### Code by whole function (link map)

"Closure entry wrappers" are `entryN` and `entryN_own`: the lambda bodies are inlined into them, so this is where the
program's lambdas are.

| family | bytes | share |
|---|---:|---:|
| program: closure entry wrappers | 1298071 | 48.5% |
| program: generated functions | 822145 | 30.7% |
| program: fmn_init (all top level values, inlined) | 322469 | 12.1% |
| libc and compiler-rt (dlmalloc, printf, float scan) | 43490 | 1.6% |
| kernel elm/virtual-dom + elm/browser | 37619 | 1.4% |
| program: other generated (main, per type helpers, ports) | 32095 | 1.2% |
| runtime: closures (pap, ap) | 30581 | 1.1% |
| kernel elm/regex | 29902 | 1.1% |
| kernel elm/json | 16874 | 0.6% |
| runtime: scheduler, platform, ports | 14155 | 0.5% |
| kernel elm/core String, Char | 12713 | 0.5% |
| runtime: Vector, Array, sort | 6524 | 0.2% |
| runtime: reference counting (out of line) | 3689 | 0.1% |
| kernel elm/parser | 1629 | 0.1% |
| kernel elm/url | 1512 | 0.1% |
| runtime: core (fmn_rt.h) | 799 | 0.0% |
| runtime: core (fmn_debug.h) | 573 | 0.0% |
| runtime: core (fmn_base.h) | 464 | 0.0% |
| runtime: WASM host glue | 306 | 0.0% |

### Code by source line (an inlined function counts for itself)

| family | bytes | share |
|---|---:|---:|
| allocation | 1344804 | 50.3% |
| program: elm/parser | 291557 | 10.9% |
| reference counting: dup, drop, free, reuse | 245899 | 9.2% |
| runtime: core (fmn_rt.h) | 163155 | 6.1% |
| no line | 149594 | 5.6% |
| runtime: closures (pap, ap) | 98713 | 3.7% |
| program: dillonkearns/elm-markdown | 89544 | 3.3% |
| program: author/project | 54135 | 2.0% |
| libc and compiler-rt | 39947 | 1.5% |
| program: elm/core | 39360 | 1.5% |
| kernel elm/core String, Char | 33530 | 1.3% |
| kernel elm/virtual-dom + elm/browser | 29990 | 1.1% |
| kernel elm/regex | 22256 | 0.8% |
| not in the line table (prologues, locals) | 11527 | 0.4% |
| kernel elm/json | 10089 | 0.4% |
| program: elm/url | 9075 | 0.3% |
| runtime: scheduler, platform, ports | 8323 | 0.3% |
| program: other generated | 7534 | 0.3% |

"no line" is code the optimizer merged from several places.

Reference counting, by function (inline copies):

| family | bytes | share |
|---|---:|---:|
| fmn_drop | 155958 | 5.8% |
| fmn_free_obj | 75525 | 2.8% |
| fmn_reuse | 6842 | 0.3% |
| fmn_drop_shared | 6048 | 0.2% |

Per type dup and drop code written out in generated functions is counted with those functions.

### Generated code by module (whole functions, without `fmn_init`)

| family | bytes | share |
|---|---:|---:|
| elm/parser:Parser.Advanced | 1114123 | 41.6% |
| dillonkearns/elm-markdown:Markdown.Parser | 154815 | 5.8% |
| author/project:SyntaxHighlight.Language.Fmn | 106427 | 4.0% |
| elm/core:List | 102891 | 3.8% |
| dillonkearns/elm-markdown:Markdown.InlineParser | 86458 | 3.2% |
| dillonkearns/elm-markdown:Markdown.Entity | 73213 | 2.7% |
| author/project:SyntaxHighlight.Language.Elm | 72123 | 2.7% |
| dillonkearns/elm-markdown:Markdown.Renderer | 68958 | 2.6% |
| elm/url:Url.Parser | 38403 | 1.4% |
| author/project:Main | 32358 | 1.2% |
| dillonkearns/elm-markdown:HtmlParser | 27519 | 1.0% |
| elm/core:Dict | 26916 | 1.0% |

### Copies of one source function

65 functions, 729 copies, 1321472 bytes (49.4%); beyond one average copy each: 1245857 bytes

| source function | copies | distinct keys | bytes | share |
|---|---:|---:|---:|---:|
| elm/parser:Parser.Advanced.lambda@281:13 | 110 | 1 | 322790 | 12.1% |
| elm/parser:Parser.Advanced.lambda@270:13 | 94 | 1 | 238406 | 8.9% |
| elm/parser:Parser.Advanced.lambda@317:13 | 28 | 1 | 117332 | 4.4% |
| elm/parser:Parser.Advanced.lambda@395:13 | 36 | 1 | 88537 | 3.3% |
| elm/parser:Parser.Advanced.lambda@395:13~unbox | 31 | 1 | 75670 | 2.8% |
| elm/parser:Parser.Advanced.lambda@281:13~unbox | 49 | 1 | 64728 | 2.4% |
| elm/parser:Parser.Advanced.lambda@791:13 | 21 | 1 | 46508 | 1.7% |
| elm/core:List.foldrHelper | 34 | 2 | 46200 | 1.7% |
| elm/core:List.lambda@125:10 | 29 | 1 | 41653 | 1.6% |
| elm/parser:Parser.Advanced.lambda@809:13 | 33 | 1 | 38913 | 1.5% |
| dillonkearns/elm-markdown:Markdown.Renderer.lambda@338:5 | 2 | 1 | 23232 | 0.9% |
| elm/parser:Parser.Advanced.lambda@848:13 | 28 | 1 | 21659 | 0.8% |
| elm/parser:Parser.Advanced.lambda@426:13 | 8 | 1 | 20594 | 0.8% |
| elm/url:Url.Parser.lambda@208:13 | 14 | 1 | 17067 | 0.6% |
| elm/parser:Parser.Advanced.lambda@809:13~unbox | 29 | 1 | 16008 | 0.6% |
| elm/url:Url.Parser.lambda@209:15 | 14 | 1 | 15428 | 0.6% |
| elm/parser:Parser.Advanced.lambda@249:13 | 20 | 1 | 13712 | 0.5% |
| author/project:SyntaxHighlight.Line.Helpers.toLinesHelp | 3 | 3 | 12111 | 0.5% |
| elm/parser:Parser.Advanced.lambda@258:13 | 17 | 1 | 10860 | 0.4% |
| elm/core:Dict.balance | 5 | 5 | 9858 | 0.4% |

All copies of the first six have the same specialization key `()`: they are not type specializations. They come from
`Firmiana.Mono.Known` (H16 stage 1: a closure builder such as `map2 f pa pb` or `oneOf ps` is copied at the call site with
its known arguments, lifted lambdas included). In the generated C, `Parser.Advanced.lambda@281:13` has 442 definitions
today, 36 with `FIRMIANA_NO_KNOWN=1`, and 503 with the three Inline switches off (so Inline is not the source). The table
counts only what reaches the module. `entry` and `entry_own` then compile each body twice.

### Data

| family | bytes | share |
|---|---:|---:|
| string literals | 47576 | 29.2% |
| fmn_upper_tab | 30500 | 18.7% |
| fmn_slower_tab | 28660 | 17.6% |
| fmn_lower_tab | 28660 | 17.6% |
| closure code descriptors | 13680 | 8.4% |
| cloN | 5448 | 3.3% |
| fmn_ignorable_tab | 3496 | 2.1% |

The case tables are 92,572 raw / 23,629 gz / 9,471 br, about half of the data section's gz.

### bounce (today)

Code section 536,485: generated functions 34.9 %, closure wrappers 21.8 %, `fmn_init` 9.0 %, libc 8.1 %, virtual-dom and
browser kernels 7.0 %, closures runtime 5.7 %. By source line: allocation 34.0 %, closures 9.9 %, reference counting
8.9 %. `GraphicSVG` is 33 % of the code.

## Trials

Sizes are of the `.wasm` alone; add the shim (76,994 / 23,319 / 20,795; trimmed 50,878 / 15,242 / 13,688). `time` is the
geometric mean over the 8 compute programs relative to the unchanged build, `worst` the worst of them. The other five
programs run 5 to 15 ms and mostly measure engine start. The machine was loaded (load 3 to 5); repeats of one variant in
two runs agreed to 0.01 on the mean, single programs vary by about 10 %. A dash: not timed.

Names: `X-ool` = that runtime function made `noinline` in a copy of the generated C; `alloc-refill-ool` = the pool pop
stays inline, an empty free list is a call; `init-cold` = top level values use the existing `fmn_alloc_cold`; `no-packing`
= `wasm-opt --skip-pass=memory-packing` (same code, only the data differs); `no-...` = `FIRMIANA_NO_...` set for the compile.

#### One change at a time: flags and link

| variant | site raw | site gz | site br | bounce raw | bounce gz | bounce br | time wasmtime / node | worst |
|---|--:|--:|--:|--:|--:|--:|--:|---|
| base | 2,844,973 | 387,045 | 221,732 | 583,121 | 128,558 | 94,692 | 1.00 / 1.00 | 1.00 |
| Oz | 1,899,083 | 298,932 | 182,125 | 406,084 | 104,426 | 80,234 | 1.06 / 1.08 | 1.32 (BinaryTrees, node) |
| Os | 1,930,478 | 308,125 | 188,319 | 420,208 | 109,870 | 83,270 | — | — |
| wopt-O3 | 2,179,944 | 353,846 | 216,931 | 491,632 | 122,522 | 91,611 | — | — |
| wopt-Oz | 2,011,034 | 347,849 | 217,458 | 488,783 | 122,738 | 91,518 | 1.00 / 0.98 | 1.10 (WordFreq, wasmtime) |
| wopt-Oz+no-packing | 2,020,967 | 338,622 | 211,129 | 492,819 | 119,025 | 89,971 | 1.00 / 0.98 | 1.10 (WordFreq, wasmtime) |
| flto | 2,844,300 | 386,114 | 220,925 | 584,481 | 127,213 | 94,650 | — | — |
| gc-sections | 2,844,973 | 387,045 | 221,732 | 583,121 | 128,558 | 94,692 | — | — |
| jump-tables | 2,837,473 | 382,727 | 218,806 | 580,139 | 125,618 | 92,538 | 1.06 / 1.00 | 1.32 (BinaryTrees, wasmtime) |
| merge-functions | 2,460,525 | 368,739 | 221,072 | 560,247 | 127,983 | 94,524 | 1.01 / 0.99 | 1.09 (Spectral, wasmtime) |

#### One change at a time: edits of the generated C

| variant | site raw | site gz | site br | bounce raw | bounce gz | bounce br | time wasmtime / node | worst |
|---|--:|--:|--:|--:|--:|--:|--:|---|
| dup-ool | 2,809,127 | 381,304 | 216,088 | 574,456 | 126,712 | 93,243 | — | — |
| drop-ool | 2,726,086 | 370,008 | 215,486 | 565,929 | 125,101 | 92,398 | — | — |
| free-ool | 2,773,701 | 378,643 | 219,099 | 566,560 | 127,549 | 93,823 | — | — |
| dupdrop-ool | 2,682,093 | 365,251 | 209,608 | 556,835 | 122,987 | 91,227 | — | — |
| rc-ool | 2,611,564 | 357,518 | 207,648 | 540,272 | 122,106 | 90,484 | — | — |
| alloc-refill-ool | 2,210,071 | 337,628 | 201,627 | 512,593 | 121,910 | 90,452 | 0.99 / 1.02 | 1.06 (Fannkuch, node) |
| alloc-ool | 1,535,322 | 291,160 | 184,705 | 402,691 | 111,325 | 84,699 | 1.06 / 1.09 | 1.30 (BinaryTrees, node) |
| rcalloc-ool | 1,287,532 | 266,163 | 171,268 | 357,082 | 104,195 | 80,870 | 1.36 / 1.52 | 2.29 (Spectral, node) |
| no-always-inline | 2,718,565 | 368,688 | 214,044 | 574,872 | 125,118 | 92,576 | — | — |
| init-cold | 2,648,010 | 367,201 | 211,922 | 571,702 | 127,830 | 93,987 | — | — |

#### One change at a time: switches the compiler already reads (code generation)

| variant | site raw | site gz | site br | bounce raw | bounce gz | bounce br | time wasmtime / node | worst |
|---|--:|--:|--:|--:|--:|--:|--:|---|
| no-clo-steal | 2,270,269 | 342,247 | 209,914 | 537,664 | 123,980 | 91,842 | 1.07 / 1.05 | 1.48 (SieveStream, wasmtime) |
| no-inline | 2,953,427 | 393,145 | 223,828 | 584,076 | 128,647 | 94,583 | — | — |
| no-lifted-inline | 2,870,200 | 390,867 | 222,847 | 583,121 | 128,558 | 94,692 | — | — |
| no-inline2 | 2,850,907 | 389,161 | 222,464 | 583,121 | 128,558 | 94,692 | — | — |
| no-known | 1,919,474 | 329,845 | 204,689 | 584,076 | 128,647 | 94,583 | 1.03 / 1.02 | 1.26 (NBody, wasmtime) |
| no-spec | 2,798,814 | 375,459 | 218,078 | 571,023 | 127,219 | 93,745 | — | — |

#### Combinations

| variant | site raw | site gz | site br | bounce raw | bounce gz | bounce br | time wasmtime / node | worst |
|---|--:|--:|--:|--:|--:|--:|--:|---|
| alloc-refill-ool+wopt-Oz | 1,567,763 | 312,964 | 198,486 | 425,660 | 117,317 | 87,812 | 0.99 / 0.99 | 1.08 (WordFreq, wasmtime) |
| alloc-refill-ool+init-cold+wopt-Oz | 1,480,676 | 305,819 | 195,531 | 420,593 | 115,499 | 87,610 | — | — |
| alloc-refill-ool+wopt-Oz+no-packing | 1,577,696 | 301,613 | 191,987 | 429,694 | 113,294 | 85,759 | 0.99 / 0.99 | 1.08 (WordFreq, wasmtime) |
| Oz+wopt-Oz | 1,340,598 | 278,251 | 180,881 | 339,490 | 101,344 | 77,978 | 1.05 / 1.08 | 1.40 (BinaryTrees, node) |
| alloc-ool+wopt-O3 | 1,185,969 | 277,736 | 182,352 | 335,593 | 106,646 | 81,953 | — | — |
| alloc-ool+init-cold+wopt-Oz | 1,089,003 | 274,632 | 182,889 | 334,780 | 106,734 | 82,062 | — | — |
| alloc-ool+wopt-Oz | 1,086,463 | 274,506 | 182,350 | 334,708 | 106,708 | 81,806 | 1.04 / 1.09 | 1.30 (BinaryTrees, node) |
| alloc-ool+wopt-Oz+no-packing | 1,096,396 | 263,828 | 176,090 | 338,744 | 103,280 | 80,443 | 1.04 / 1.09 | 1.30 (BinaryTrees, node) |
| Oz+alloc-refill-ool+wopt-Oz | 1,339,544 | 263,687 | 173,479 | 340,600 | 99,764 | 76,927 | 1.04 / 1.07 | 1.40 (BinaryTrees, node) |
| Oz+alloc-ool | 1,340,421 | 253,031 | 163,660 | 335,173 | 96,776 | 75,680 | 1.11 / 1.15 | 1.63 (BinaryTrees, node) |
| rcalloc-ool+wopt-Oz | 879,500 | 250,026 | 169,014 | 291,096 | 101,136 | 78,463 | — | — |
| Oz+alloc-ool+init-cold+merge-functions+wopt-Oz | 961,532 | 239,681 | 163,158 | 280,781 | 94,478 | 73,983 | — | — |
| Oz+alloc-ool+init-cold+wopt-Oz | 953,876 | 238,549 | 162,369 | 279,325 | 94,238 | 73,706 | — | — |
| Oz+alloc-ool+wopt-Oz | 951,342 | 238,483 | 162,287 | 279,311 | 94,207 | 73,821 | 1.11 / 1.15 | 1.66 (BinaryTrees, node) |
| Oz+alloc-ool+jump-tables+wopt-Oz | 948,976 | 237,709 | 161,461 | 278,563 | 93,667 | 73,382 | — | — |
| Oz+alloc-ool+free-ool+wopt-Oz | 907,739 | 235,187 | 161,331 | 267,456 | 93,426 | 73,369 | 1.17 / 1.24 | 1.93 (BinaryTrees, node) |
| alloc-ool+init-cold+wopt-Oz+no-known+no-clo-steal | 787,916 | 233,110 | 163,237 | 318,675 | 103,803 | 79,960 | — | — |
| Oz+rcalloc-ool | 1,100,680 | 229,541 | 151,656 | 289,722 | 91,669 | 72,472 | 1.41 / 1.60 | 2.32 (NBody, node) |
| Oz+alloc-ool+wopt-Oz+no-packing | 961,275 | 229,341 | 156,043 | 283,349 | 90,474 | 71,568 | 1.11 / 1.15 | 1.66 (BinaryTrees, node) |
| Oz+rcalloc-ool+jump-tables | 1,093,710 | 226,733 | 150,331 | 287,652 | 90,451 | 71,632 | — | — |
| Oz+alloc-ool+wopt-Oz+no-known | 739,793 | 219,297 | 153,097 | 279,923 | 94,275 | 73,765 | — | — |
| Oz+rcalloc-ool+wopt-Oz | 752,202 | 217,752 | 151,477 | 237,566 | 89,232 | 70,228 | 1.42 / 1.60 | 2.34 (NBody, node) |
| Oz+alloc-ool+wopt-Oz+no-clo-steal | 762,720 | 217,161 | 152,702 | 265,141 | 91,652 | 71,702 | — | — |
| Oz+alloc-ool+jump-tables+wopt-Oz+no-clo-steal | 760,447 | 216,685 | 152,148 | 264,337 | 90,577 | 71,462 | — | — |
| Oz+rcalloc-ool+jump-tables+wopt-Oz+flto | 749,351 | 214,596 | 151,023 | 238,380 | 89,762 | 70,270 | — | — |
| Oz+rcalloc-ool+jump-tables+wopt-Oz | 749,570 | 214,277 | 150,158 | 236,897 | 88,942 | 69,943 | 1.52 / 1.57 | 2.54 (BinaryTrees, wasmtime) |
| Oz+rcalloc-ool+jump-tables+wopt-Oz+no-packing | 759,507 | 205,230 | 143,732 | 240,935 | 85,506 | 68,203 | 1.52 / 1.57 | 2.54 (BinaryTrees, wasmtime) |
| Oz+alloc-ool+init-cold+wopt-Oz+no-known+no-clo-steal | 654,430 | 204,083 | 145,001 | 265,767 | 91,726 | 71,714 | — | — |
| Oz+alloc-ool+wopt-Oz+no-known+no-clo-steal | 652,017 | 204,040 | 144,862 | 265,753 | 91,706 | 71,721 | 1.28 / 1.28 | 1.82 (SieveStream, wasmtime) |
| Oz+rcalloc-ool+jump-tables+wopt-Oz+no-clo-steal | 618,349 | 197,215 | 140,993 | 228,059 | 86,378 | 68,114 | — | — |
| Oz+rcalloc-ool+jump-tables+wopt-Oz+no-known | 597,191 | 197,157 | 142,080 | 237,158 | 88,986 | 69,940 | — | — |
| Oz+alloc-ool+wopt-Oz+no-packing+no-known+no-clo-steal | 661,967 | 193,831 | 138,599 | 269,801 | 88,276 | 69,665 | 1.28 / 1.28 | 1.82 (SieveStream, wasmtime) |
| Oz+rcalloc-ool+jump-tables+wopt-Oz+no-known+no-clo-steal | 545,916 | 186,499 | 135,369 | 228,320 | 86,422 | 68,258 | — | — |

Findings on the items asked for:

- `-flto`, `--gc-sections`: no effect (one translation unit; wasm-ld drops unused sections already).
- `-fno-jump-tables` is from W4b (3392aa39): Cranelift turns `br_table` into a clamped indirect jump (BinaryTrees was
  27 % faster without tables). Still true: with tables BinaryTrees is 1.32 under wasmtime (node 1.00), and size changes
  by about 1 %. Keep it.
- `-fmerge-functions` is only accepted as `-Xclang -fmerge-functions`; it cuts raw size 14 % but gz 5 %, and nothing on
  top of the best combination.
- `wasm-opt -O3` is no better than `-Oz` in size. Its memory packing pass makes the data compress 9 KB worse.
- **clang runs `wasm-opt` by itself when one is on `PATH`** (seen with `-###`: `wasm-opt x.wasm -O2`). So today's module
  depends on the user's `PATH`. None was on it for these measurements.

## Checks of the best build

`website/wasm-trial/browser.js` and `report.py` (from a copy of the outputs, headless Chrome) against Elm's JavaScript:
text equal 24/24 routes, screenshots equal 24/24, menu click and bounce click the same, no console errors. The trimmed
shim was the one served. The `body HTML` column differs as in FINDINGS.md item 1.

## What is left, against Elm

Best site build, gz 244,583 against Elm's 92,907:

| part | raw | gz |
|---|--:|--:|
| code | 789,004 | 177,477 |
| data | 165,401 | 48,174 |
| other sections | about 7,000 | about 4,000 |
| shim | 50,878 | 15,242 |

Inside the code (measured before `wasm-opt`, which drops the line table: 1,170,708 bytes): `Parser.Advanced` is still
45 %, 774 copies of 75 source functions are 54 %, inlined reference counting is 21 %. So the next cuts are in code
generation, not in flags:

1. Copies of the parser lambdas. With today's switches on top of the best settings, `no-known` + `no-clo-steal` give
   site wasm 661,967 / 193,831 / 138,599 (gz -15 %) at time 1.28 / 1.28. Too slow as it stands. A smaller budget for
   Known in page builds (`FIRMIANA_KNOWN_BUDGET` exists, not tried here) needs its own measurement, with a parser-heavy
   timing.
2. One body for `entry` and `entry_own`: `no-clo-steal` alone is gz -9 % of the best build's wasm, time 1.07 / 1.05 on
   the unchanged build.
3. Case tables as ranges instead of one record per character: at most about 20 KB gz.

## Proposed change slice: WASM-SIZE-1 (page builds only)

Applies to release reactors (`x.mjs`, `x.html`). WASI commands and `--debug` stay as they are.

1. New `terminal/src/WasmSize.hs`: the page flags (`-Oz -fno-jump-tables -DFMN_SMALL`), finding and running `wasm-opt`,
   trimming the shim.
2. `Wasm.hs`: the reactor branch takes those flags. Every WASM link gets `--no-wasm-opt`; `wasm-opt` is then run by us
   (`FIRMIANA_WASM_OPT`, else `PATH`) with `-Oz --skip-pass=memory-packing` and the feature flags of `variants.py`
   (`WOPT_FEATURES`). Without one, the step is skipped: site wasm 1,340,421 / 253,031 / 163,660 instead.
3. `runtime/fmn_rt.h`: under `FMN_SMALL`, `fmn_alloc` is `static FMN_NOINLINE`. No other runtime function changes.
4. `WasmReactor.shimText`: drop whole-line comments, blank lines and indentation (8 KB gz). Check the multi-line
   template literals when doing it; only the site's two pages were run here.

Gates: the gate steps that build or run page modules (`wasm`, `attach-wasm`, `wasm-ports`, `wasmyield`, `hostrx`, `dom`,
`webhtml`, `guiapp`, `webhttp`, `webfile`, `gui-cmd`, `guir5`, `compat`, `pgwasm`) once with and once without `wasm-opt`;
`wasm-bench` unchanged (commands); a new step that builds one fixed page and fails above a size limit; the site's 24
route comparison by hand. Add a deep recursion case for a page: `-Oz` may change the engine stack used per call, which
was not measured.

Decisions for the user:

- Size as the default for pages, or behind a flag.
- The 11 / 15 % (BinaryTrees up to 66 %) on compute. A cheaper step is `alloc-refill-ool` in place of `alloc-ool`
  (site wasm gz about 301 KB instead of 229 KB, time 0.99).
- `wasm-opt` as an optional tool: the output then depends on whether it is installed.

## Not measured

- Run time of the pages themselves. The wasm-bench programs are commands without parser combinators or a DOM.
- Page start-up time, engine stack depth, browsers other than Chrome.
- Native builds and WASI command sizes.
