# WASM-SIZE-1: smaller WebAssembly page builds

19 December 2026, branch `feat/wasm-size1` from `integ/dec24` e1eb9dce. The measurements behind it are
`docs/notes/WASM-SIZE.md` on branch `measure/wasm-size` (4b742414).

## What a build does now

A **page** is a release reactor: `NAME.mjs`, a WebAssembly `NAME.html`, the page inside a `.gui`.

| | default | `--small` |
|---|---|---|
| clang | `-O2 -DFMN_PAGE` | `-Oz -DFMN_PAGE -DFMN_SMALL` |
| allocator | the pop of a free list inline, an empty list is a call | one function |
| `wasm-opt`, when there is one | `-Oz --skip-pass=memory-packing` | the same |
| `NAME.mjs` | comment lines, blank lines and indentation dropped | the same |

- `wasm-opt`: `FIRMIANA_WASM_OPT`, else `PATH`. A line on stderr names it and its version (`make` has no `--verbose`). Without
  one nothing is said. A failing one is an error when `FIRMIANA_WASM_OPT` names it, and a note when it came from `PATH` (the
  module then stays as clang made it). It is not shipped.
- Every WASM link has `--no-wasm-opt`: clang 23 otherwise runs a `wasm-opt` it finds on `PATH` with `-O2`, so the module
  depended on the machine.
- WASI commands, `--debug` pages and native builds are as before. `--small` is accepted and does nothing there. Native
  executables and command `.wasm` files of two benchmarks are byte identical to `elmficINTEG24`'s.
- Code: `terminal/src/WasmSize.hs` (flags, `wasm-opt`, the shim; `compactShim` moved there from `WebHtml`), `runtime/fmn_rt.h`
  (`FMN_PAGE`, `FMN_SMALL`).

## Sizes

The Firmiana website at the gate's pin (95643f2d) and its bounce page, bytes: raw / `gzip -9` / `brotli -q 11` of the `.wasm`.
"old" is `elmficINTEG24`, `wasm-opt` is binaryen 123.

| | site | bounce |
|---|--:|--:|
| old | 2,969,497 / 426,894 / 253,854 | 583,364 / 128,530 / 94,677 |
| default | 2,325,385 / 376,427 / 233,336 | 512,772 / 122,170 / 90,509 |
| default, `wasm-opt` | 1,687,311 / 339,995 / 223,896 | 429,820 / 113,322 / 85,751 |
| `--small` | 1,443,556 / 290,097 / 195,076 | 335,321 / 96,812 / 75,638 |
| `--small`, `wasm-opt` | 1,061,103 / 266,789 / 186,428 | 283,446 / 90,548 / 71,978 |

`NAME.mjs`: 76,994 / 23,310 / 20,772 before, 50,878 / 15,233 / 13,688 now, the same for every program.

WASM-SIZE quotes 387, about 302 and about 229 KB: it measured an earlier state of the website, which the old compiler now
builds at 429 KB gzipped. On the same sources this build's `.wasm` sizes equal those of WASM-SIZE's trial script
(`alloc-refill-ool+wopt-Oz+no-packing` and `Oz+alloc-ool+wopt-Oz+no-packing`) to the byte.

## Speed

The 13 wasm-bench programs built as commands, with a page's flags and runtime macros: run time over the unchanged build,
geometric mean of the 8 compute programs, best of 5, under wasmtime and node (machine loaded, load about 2.5).

| | wasmtime | node | worst |
|---|--:|--:|---|
| default | 0.98 | 1.01 | 1.05 (Spectral, node) |
| default, `wasm-opt` | 0.99 | 1.01 | 1.05 (WordFreq, wasmtime) |
| `--small` | 1.11 | 1.15 | 1.66 (BinaryTrees, node) |
| `--small`, `wasm-opt` | 1.12 | 1.15 | 1.68 (BinaryTrees, node) |

## Checks

- Step `wasmsize` (`firmiana-tests/wasmsize/run.py`): a deep recursion page in both modes, builds without any `wasm-opt`,
  stand-ins showing who runs `wasm-opt` and with what, and a real one when there is one.
- Maximum depth of that page's recursion under node: about 7,800 frames before, about 8,300 in every mode now.
- Step `site` builds default and `--small`, compares both with Elm's JavaScript build and limits the gzipped size of
  `main.wasm` and `bounce.wasm` in both (`sizes.json`, recorded without `wasm-opt`; with one they are smaller).

## Not done

- `--small` with an output that is not a page is ignored, not reported.
- Run time of the pages themselves is not measured (the timings are of command line programs with the page's flags).
- The next cuts are in code generation (copies of the parser lambdas, one body for `entry` and `entry_own`): WASM-SIZE,
  "What is left".
