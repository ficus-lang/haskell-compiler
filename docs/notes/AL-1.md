# AL-1: the pool with page bitmaps in the single threaded runtime, 23 December 2026

Branch `perf/al1` from 20e8e885. Option D of ALLOC-LOC.md (branch `design/alloc-loc`), after the trial AL-0 (`perf/al0`).

## As built

- `runtime/fmn_pool.h` (new, embedded after `fmn_rt.h` in `CRuntime.prelude`, one line there) is the pool; `fmn_rt.h` keeps the inline
  paths, which are unchanged but for the call of `fmn_pool_refill` when a class list is empty.
- On by default. `-DFMN_NO_BITMAP_POOL` gives the old pool: the machine code of the five programs below is then identical to that of
  elmficHead's C. Never used by `FMN_NO_POOL`, `FMN_PAGE` and `FMN_SMALL` builds. MT programs: the runtime text is identical to that of
  20e8e885 (their pool is AL-2).
- `fmn_free_slow` counts the objects of a walk (leaves not counted). After `FMN_BULK_N` = 4096 it goes on in `fmn_free_bulk`, which marks
  cells in a bitmap. An empty class list is refilled with up to 64 cells in address order, marked ones first, else fresh ones.
- **Different from AL-0: where the page headers are.** AL-0 had a header of 1 KB in each 64 KB page. That hole doubles the L2 misses of a
  walk over a large tree: bintree +15% cycles with no cell ever marked, and the old pool with the same holes added loses as much. Now
  the headers and one bitmap are at the start of each 1 MB aligned slab. A mark is one bitmap write and one comparison.
- The alignment costs up to 1 MB of address space, never touched, per malloc'd block; blocks grow from 1 to 16 slabs with the heap (for
  wasm32's 4 GB).

## Measurements

`firmiana-tests/al1/bench.py`: medians of 5 interleaved rounds, one pinned CPU, gcc -O2, load 4.2 (post-46 and other sessions).

| program | pool | G cycles (min .. max) | G instr. | s | peak RSS, MB |
|---|---|--:|--:|--:|--:|
| pool-scatter | old | 5.087 (5.004 .. 5.262) | 4.148 | 1.12 | 119.3 |
| pool-scatter | new | 1.981 (1.938 .. 2.024) | 4.470 | 0.48 | 120.9 |
| rbtree | old | 3.022 (2.970 .. 3.034) | 7.563 | 0.66 | 21.9 |
| rbtree | new | 2.560 (2.507 .. 2.679) | 7.680 | 0.56 | 22.3 |
| rbtree_ck | old | 16.070 (16.006 .. 16.476) | 8.260 | 3.44 | 119.4 |
| rbtree_ck | new | 4.106 (4.077 .. 4.171) | 8.963 | 0.94 | 121.0 |
| cfold | old | 0.273 (0.216 .. 0.356) | 0.296 | 0.06 | 9.8 |
| cfold | new | 0.197 (0.190 .. 0.213) | 0.305 | 0.04 | 10.1 |
| cfold100 | old | 4.168 (3.941 .. 4.609) | 2.946 | 0.89 | 9.8 |
| cfold100 | new | 2.523 (2.289 .. 2.669) | 3.045 | 0.54 | 9.9 |
| bintree | old | 0.817 (0.765 .. 0.836) | 2.777 | 0.18 | 14.6 |
| bintree | new | 0.888 (0.864 .. 0.943) | 3.142 | 0.19 | 14.8 |

pool-scatter: 5 repetitions of 420000; the others 10 repetitions (cfold100: 100), sizes of `bench/morphic`; bintree: `firmiana-tests/bintree`.

**bintree is slower** (limit of ALLOC-LOC.md: 1%). It frees its trees in the order of their addresses, so the old pool already gives the
cells back in order. About half of the loss is the count at each object, half the marks. Tried and dropped:

- counting only where the walk goes on along a chain or pops the drop stack, N = 512 to 4096: bintree +13% in place of +16% (same
  rounds), but cfold100 loses its gain (3.7 to 4.0 against 2.5);
- marking only while the cells often change page (over 4 changes in 1024 objects): bintree +13%, rbtree_ck 7.7 in place of 4.4.

## Tests

- **New `runtime/test_pool.c`** (in `runtime/test.sh`, also under TinyC; by hand for wasm32): every class, N - 1, N and N + 1 objects,
  partly free pages, address order, random trees of mixed classes against a model, frees and large drops while a class is refilled from
  the bitmaps, release and use again. gcc, clang, tcc, wasm32 (wasmtime), ASan+UBSan+FMN_CHECK with N = 1, 64, 4096: pass. Pools broken
  on purpose (queue loses pages, first word not lowered, marks not cleared) fail or hang.
- **`runtime/test.sh`**: 109 ok, 0 fail, also with `RT_FLAGS=-DFMN_NO_BITMAP_POOL`. `SAN=1 SAN_POOL=1` (new: the pool kept under
  ASan), N = 4096 and N = 4: 107 ok, 4 fail, test_vector_norc and test_sort_norc (gcc, clang): programs that do not count and so leak
  (AL-0: the same with the old pool). `SAN=1` (no pool): the same 16 leak failures as 20e8e885.
- **The five programs** at small sizes: tcc, wasm32 (also N = 4 with FMN_CHECK), ASan+UBSan with the pool kept and N = 4: output equal.
- **Gates** (`BIN=firmiana-tests/al1/elm`: elmficHead, whose C gets this tree's runtime by `splice.py`): runtime pass, examples
  402 ok, fbip 39 ok, mtf1 449 + 120 runs, 0 failed. rcgate-san not run: gates.sh refuses it outside nq without `FIRMIANA_GATES_FORCE`.

**Job al1** (a5725bdb0, BIN=elmficAL1): all 19 steps pass, with lib-rcsan, ex-rcsan, rcgate-san, bench, wasm, tcc, fixedpoint, winself.


## elmficAL1

Built from 000b33c4f (the runtime embedded). `firmiana-tests/al1/cmpc.py elmficAL1 elmficHead` over 100 programs (suite, e1p, effects,
effects2, effects3, e2review, effects3c, mtf1, cfold, rbtree, rbtree_ck, bintree), each with --rc and --no-rc: the program text is equal in all 200; the
runtime text of the 184 single threaded ones is 20e8e885's with this branch's fmn_rt.h and fmn_pool.h in place; the 16 MT texts are
equal as a whole; the 92 single threaded --rc objects (gcc -O1) built with `-DFMN_NO_BITMAP_POOL` are equal to those of elmficHead's C.

## The compiler compiling itself

`firmiana-tests/al1/selftime.py`: `nq/bin/al1-e1` (new) against `bin/firmianaE1INTEG28` (old: same compiler sources, the old pool; both gcc -O1), 3 rounds,
alternating, one scope, exclusive gate lock, load 1.3 to 2.8. Input for both: the translated compiler of integ/dec29 39db560a (the
one at hand; a little newer than either binary). Medians:

| | G cycles | G instr. | s wall | s CPU | peak MB |
|---|---|---|---|---|---|
| old | 642.3 (639.7 .. 652.0) | 726.3 | 134.8 | 132.5 | 1779 |
| new | 437.9 (437.7 .. 439.5) | 737.9 | 93.3 | 92.2 | 1805 |
| change | -31.8% | +1.6% | -30.8% | -30.4% | +1.5% |

The program text of the C written is equal in all six runs.

## node's crash in wasm-bench (firmiana-post-47, 24 Dec)

node (run_wasi.mjs, WordFreq) ended with SIGSEGV. **A bug of node's WASI, not of the pool**: V8 calls `fd_write` from wasm as a fast API call,
`uvwasi_fd_write` reports a malloc to V8 (AdjustAmountOfExternalAllocatedMemory), and over about 32 MB that finishes a Mark-Compact inside the
call, which does not see the stack: the core has forwarding addresses behind every moved object of the JavaScript frames, and
`WASI.start` then reads its `this` (KeyedLoadIC_Megamorphic). The pool only makes WordFreq large enough: its blocks are 2 MB on wasm32 for the
first slabs (one slab and up to one for the alignment), so its memory grows to 36 MB in place of 26 MB (13 grows either way).

| WordFreq, runs that crashed | node 21.5 | node 20.20 | wasmtime |
|---|---|---|---|
| elmficINTEG29 | 0 of 420 | - | 0 of 5 |
| elmficINTEG30 | 21 of 420 | 65 of 200 | 0 of 5 |
| elmficINTEG30, `-DFMN_NO_BITMAP_POOL` | 0 of 420 | - | 0 of 5 |
| plain C, 40 MB, writes between the grows | 100 of 100 | 80 of 80 | - |
| plain C, 20 MB | - | 0 of 80 | - |

Peak RSS under node 72 to 80 MB for all three, wasmtime 37 to 40 MB. **Fix**: run_wasi.mjs turns the fast API calls off. **Test**: `firmiana-tests/runall/node_gc.py`
(the plain C program, 3 runs under node) at the end of the wasm step; it fails with the old runner under both nodes.

The two WORSE ratios of node/wasmtime are not the pool's (best of 10, INTEG29 / INTEG30 / no pool: BinaryTrees 0.98 / 1.05 / 1.04, Spectral
1.42 / 1.40 / 1.36), and firmiana-post-45 and earlier jobs have them too: the baseline of 29 Nov is old.
