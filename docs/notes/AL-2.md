# AL-2: the pool with page bitmaps in the multi-threaded runtime, 24 December 2026

Branch `perf/al2` from 8790a1acf (INTEG-30: it has AL-1 and DROPALL-MT). AL-1.md explains the pool, ALLOC-LOC.md the design (branch
`design/alloc-loc`). Runtime only: no compiler change, and the C of a single threaded program is that of the base.

## As built

| file | what |
|---|---|
| `runtime/fmn_mt_slab.h` (new) | the heaps and slabs (moved from `fmn_mt_pool.h`); with bitmaps: pages, marks, refill in address order, as `fmn_pool.h`, all of it per thread |
| `runtime/fmn_mt_bulk.h` (new) | the rest of a drop walk after `FMN_BULK_N` = 4096 objects: marks cells in place of pushing them |
| `runtime/fmn_mt_pool.h` | the remote list; a drain puts its first `FMN_BULK_N` cells on the class lists and marks the rest |
| `runtime/fmn_mt_drop.h` | `fmn_free_slow` counts the objects of a walk and goes on in `fmn_free_bulk` |

On by default; `-DFMN_NO_BITMAP_POOL`, AL-1's switch, now also gives an MT program its old pool (the same instructions as the base's C
in both benchmark programs). `fmn_mt_free.h` and the inline paths of `fmn_alloc` are unchanged.

## Threads

**Only the owner of a slab reads or writes its page headers and bitmap**, so they need no atomics. The other threads read one field of a
slab, `owner`, which has a cache line of its own that nobody writes once the slab is in use.

| a cell that dies in a large walk | goes |
|---|---|
| of this thread's slab, crossed or not | into the bitmap |
| of another thread's slab, crossed | on the owner's remote list, as before; the owner marks it when it drains the list |
| of another thread's slab, never crossed (a thread ended, this one drops what it left) | on this thread's class list, as before |
| huge or malloc'd | back to the system, as before |

So the walk tests the owner of every cell, where `fmn_free_obj` tests only crossed ones. What T1c-1 promises still holds: a crossed cell goes
home and is never adopted, a push on a remote list is one compare-and-swap, the owner takes the whole list with one exchange, and the slabs
of a thread that ended stay until `fmn_mt_pool_release_all`.

## Measurements

`firmiana-tests/al2/bench.py` under the exclusive gate lock: medians of 5 interleaved rounds, one CPU of each of the 8 cores, gcc -O2. Old is the
C of firmianaE1INTEG30, new the same C with this runtime (`splice.py`), equal to that of elmficAL2.

| program | workers | old, G cycles (min .. max) | new, G cycles (min .. max) | cycles | old, G instr. | new | instr. | old, s | new | old, MB | new |
|---|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|
| pool-scatter | 1 | 47.400 (47.302 .. 48.125) | 8.833 (8.785 .. 8.863) | -81.4% | 20.608 | 22.845 | +10.9% | 9.41 | 1.82 | 119.4 | 120.9 |
| pool-scatter | 8 | 20.735 (20.577 .. 21.102) | 11.451 (11.391 .. 11.553) | -44.8% | 21.011 | 22.705 | +8.1% | 0.70 | 0.44 | 937.0 | 949.8 |
| binary-trees | 1 | 4.790 (4.742 .. 4.846) | 5.461 (5.456 .. 5.482) | +14.0% | 17.410 | 19.843 | +14.0% | 0.99 | 1.13 | 98.8 | 100.3 |
| binary-trees | 8 | 6.233 (6.181 .. 6.324) | 6.641 (6.580 .. 6.812) | +6.5% | 17.542 | 19.788 | +12.8% | 0.28 | 0.30 | 267.2 | 271.6 |
| binary-trees | 16 | 11.569 (11.366 .. 11.883) | 11.856 (11.735 .. 11.955) | +2.5% | 17.693 | 19.725 | +11.5% | 0.31 | 0.31 | 459.9 | 467.1 |
| cross | 1 | 12.109 (12.084 .. 12.185) | 11.364 (11.356 .. 11.398) | -6.2% | 27.492 | 28.045 | +2.0% | 2.75 | 2.62 | 933.0 | 944.7 |
| cross | 8 | 19.797 (18.999 .. 19.999) | 17.018 (16.838 .. 17.596) | -14.0% | 27.939 | 29.274 | +4.8% | 0.71 | 0.63 | 942.1 | 955.1 |
| cross | 16 | 18.868 (18.507 .. 19.003) | 17.821 (17.281 .. 18.208) | -5.5% | 28.291 | 28.789 | +1.8% | 0.81 | 0.76 | 1875.4 | 1901.4 |

pool-scatter, cross: `firmiana-tests/al2/src/Al2.fmn`, 8 processes with 3 repetitions of 420000 each. In `cross` a child process builds the
trees and sends them, so with 8 workers every cell dies on another thread than its owner's. binary-trees: `bench/clbg`, 20.

**Corrected on 24 December (AL-1b)**: this table had two more rows, rbtree_ck, with the same figures as pool-scatter. The kernels `scatter` and `ck` of
Al2.fmn build and drop the same trees and differ only in what the last fold counts, so they are one result, not two. `ck` is not the
program `bench/morphic/rbtree_ck`, which is single threaded and is measured in AL-1.md and AL-1b.md.

The rows with 16 workers were added then: the same script and programs, every CPU of the 8 cores (two threads a core).

**binary-trees is slower**, and the condition of ALLOC-LOC.md for this step ("no speed lost at 1, 8, 16 workers") is not met there. It frees its
trees in the order of their addresses, so the old pool already gives the cells back in order, and what is left is the count at each
object and the marks. AL-1 has the same loss on bintree, and lists what was tried against it. AL-1b.md has what was done about it.

The order of the frees decides how much there is to gain: a version of pool-scatter that gave its trees to a function, which took the
last one out before it dropped them, scattered little, and gained 8 to 15% in place of 81% (1 worker, single rounds).

## Tests

- **New `runtime/test_pool_mt.c`** (in `runtime/test.sh`, also under ThreadSanitizer): who marks which cell, for each row of the table above;
  the drain; no growth over 20 rounds; four threads that drop each other's random trees, some of them shared, checked against their
  sums. gcc, clang, ASan+UBSan+FMN_CHECK, N = 100 to 4096: pass. Three runtimes broken on purpose fail it: no owner test (10 lines),
  a drain without marks, a refill that skips the bitmaps.
- `test_conc` also with `FMN_BULK_N` = 4 (nearly every walk and drain in the bitmaps; also under ThreadSanitizer) and with the old pool.
- The benchmark program with N = 16: ThreadSanitizer 0 reports; ASan+UBSan+FMN_CHECK live 0, owner faults 0, with 0 and 8 workers; tcc.
- clang has no working ThreadSanitizer runtime on this machine: those lines are skipped, as before.

- **Gates**: with elmficAL2 (built from 452fbb1cc; no runtime file changed after it) runtime 0 lines other than ok and skip, examples 424 ok, fbip 39 ok and
  0 failures, t1a all ok. The job
  `al2` has runtime, mtf1, deadlock, pools, t1c2 and t1c3 (both with ThreadSanitizer and ASan), t1c4, t1c4r, rcgate-san, guiapp, win, and the
  stress loop of t1c3r under both sanitizers (`firmiana-tests/al2/stress.sh`).
