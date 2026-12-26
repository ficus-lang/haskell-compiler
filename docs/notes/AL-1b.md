# AL-1b: no marks while large walks free in address order, 24 December 2026

Branch `perf/al1b` from perf/al2 c03d47f51. Wins back what AL-1 and AL-2 cost bintree and binary-trees. Runtime only, no compiler change.
AL-1.md explains the pool, AL-2.md its multi-threaded form.

## The rule

`fmn_walk_hist` is one int, a global in a single threaded program and one per thread in an MT program.

| value | meaning | a drop walk |
|--:|---|---|
| 0 | nothing known, or the last large walk judged was not in address order | is counted; past 4096 objects it is judged |
| 1 to 16 | the last large walk judged was in address order | is plain: the old pool's loop, no count, no marks; one less is left |
| -2, -1 | the plain walks are used up | is counted; if neither is large, 16 plain ones follow again |

**The judgement** costs nothing per object. When a counted walk has freed `FMN_BULK_N` = 4096 objects, the class list holds its cells in the
order it freed them. `fmn_walk_ordered` follows 256 links of the list of the class at hand: 15 of 16 must lead to a cell next to the one
before, or next but one. In order: the rest of the walk is plain and 16 plain ones follow. Not in order: the rest marks, as in AL-1.

**Why one sample is enough.** Share of the steps of more than 128 bytes in large walks, measured with a probe: bintree and binary-trees at
most 0.1%; rbtree_ck 70 and 85%, rbtree 100%, cfold100 91 to 96%, cross 69%. AL-1's attempt inside the walk counted changes of the 64 KB
page, and there rbtree_ck looks ordered as well (0 to 2%).

**Differences from the idea as given**: the 16 plain walks are walks of any size, since a walk that is not counted does not know
its size; and the walk that is judged already takes the path of its verdict.

**The loop is a macro** (`FMN_FREE_WALK`) that the plain and the counted function share. As an inline function gcc 16 laid out its blocks worse:
5 to 7% on binary-trees, with the old pool too.

`-DFMN_WALK_PLAIN=0`: no history, every large walk marks (AL-1, AL-2). `-DFMN_NO_BITMAP_POOL`: the old pool; gcc's assembly for bintree and
binary-trees is then equal to that with the runtime of perf/al2 and the same switch.

## Measurements

`firmiana-tests/al1b/bench.py` under the exclusive gate lock, G cycles, medians of 5 interleaved rounds, gcc -O2, C of firmianaE1INTEG30 with
the runtimes spliced in (equal to elmficAL1B's C in the four programs compared). ST: single threaded; a number: workers. rbtree_ck is
`bench/morphic/rbtree_ck`; pool-scatter is AL-1's, scatter-mt and cross are kernels of `firmiana-tests/al2/src/Al2.fmn`.

| program | workers | old | AL-1, AL-2 | AL-1b | against old | against AL-1, AL-2 | the same, functions aligned | instr. against old |
|---|--:|--:|--:|--:|--:|--:|--:|--:|
| bintree | ST | 0.733 | 0.833 | 0.741 | +1.1% | -11.0% | -12.9% | +0.2% |
| binary-trees | 1 | 4.826 | 5.493 | 4.851 | +0.5% | -11.7% | -11.6% | +0.5% |
| binary-trees | 8 | 6.265 | 6.629 | 6.255 | -0.2% | -5.7% | -5.2% | +0.0% |
| binary-trees | 16 | 11.569 | 11.856 | 11.500 | -0.6% | -3.0% |  | -0.5% |
| rbtree | ST | 2.699 | 2.377 | 2.346 | -13.1% | -1.3% |  | +1.6% |
| rbtree_ck | ST | 14.540 | 3.871 | 3.728 | -74.4% | -3.7% |  | +8.5% |
| cfold100 | ST | 2.843 | 1.847 | 1.858 | -34.7% | +0.6% | +0.6% | +3.9% |
| pool-scatter | ST | 4.595 | 1.868 | 1.882 | -59.0% | +0.7% |  | +7.8% |
| scatter-mt | 1 | 47.595 | 8.848 | 9.304 | -80.5% | +5.2% | -1.0% | +10.9% |
| scatter-mt | 8 | 20.598 | 11.436 | 11.848 | -42.5% | +3.6% | +0.2% | +8.1% |
| cross | 1 | 12.152 | 11.404 | 11.897 | -2.1% | +4.3% | -1.0% | +2.0% |
| cross | 8 | 19.697 | 17.177 | 18.274 | -7.2% | +6.4% | -2.0% | +5.3% |
| cross | 16 | 18.868 | 17.821 | 17.961 | -4.8% | +0.8% |  | +1.8% |

- **Within 3% of the old pool**: bintree and binary-trees, at 1, 8 and 16 workers.
- **Within 5% of AL-1 and AL-2**: all but two cells of the default builds, scatter-mt at 1 worker (+5.2%) and cross at 8 (+6.4%). The
  instructions are the same (+0.0%, +0.3%), and with `-falign-functions=64` in both builds the difference is gone (-1.0%, -2.0%). With
  the drop loops alone placed at 0, 16, 32 and 48 bytes of a line (`place.py`), scatter-mt is within 1% of AL-2 at each place. So it is
  where the changed runtime moves the program's own functions, not the pool. The same effect works the other way in rbtree_ck (-3.7%).

## The compiler's own time: 4.1% slower than AL-1

25 December 2026. Limit: within 2% of AL-1. **Missed.** The C is CR-4's stage 1 (from INTEG-31 775dfa876, whose pool is AL-1's), with AL-1b's
runtime as merged on INTEG-31 spliced in (`splice.py --base`); gcc -O1. Each compiler writes the compiler's own C, under the exclusive gate
lock, medians of 3 interleaved rounds. The C written is equal in all runs.

| runtime | G cycles | G instr. | s wall | s CPU | peak MB |
|---|--:|--:|--:|--:|--:|
| AL-1 | 526.3 | 868.3 | 107.3 | 105.7 | 2036 |
| AL-1b | 547.9 | 880.2 | 111.3 | 109.9 | 2036 |
| change | +4.1% | +1.4% | +3.7% | +4.0% | 0% |

**Why: the history, not code placement.** One binary, with the history switched by an environment variable (3 interleaved rounds): 553.4 G
cycles with it, 535.7 without, +3.3%, at +0.1% instructions. In a second run (2 rounds) a build with `-DFMN_WALK_PLAIN=0` was 0.6% slower than AL-1;
it has the 1.4% more instructions too, so those are the test and the call in each of 1833 million walks, and cost little.

A probe counted the walks:

| | history on | off |
|---|--:|--:|
| large walks judged in order / not in order | 149 / 3177 | - / 4430 |
| large plain walks | 1219 | 0 |
| cells marked, millions | 107.3 | 175.0 |
| cells given out again from the bitmaps, millions | 72.6 | 122.3 |

Large walks are 1 in 400,000 here. After one verdict "in order" the small walks use up the 16 plain turns, and only a large walk that falls on one
of the 2 counted turns of 18 can change the verdict. So 149 verdicts let about 1,100 to 1,200 large walks, a quarter of all, go plain
unjudged; 39% fewer cells are marked, and the rest come back in the order they were freed. The extra cycles come at equal instructions and
are spread over the program's functions, which fits cache misses (not counted).

**Proposal** (done in AL-1c.md): one verdict is too weak in a program with both kinds of walk. Go plain only after several verdicts "in order" in a
row (bintree and binary-trees give nothing else), or let a large plain walk be seen, so that it is judged. The runtime is unchanged.

## What it does not do

- **A program that never drops a large structure** has history 0 and still pays for the count.
- **A new thread starts at 0**: in binary-trees with 1 worker the small trees are counted until the worker drops its first large one (54% of
  the objects).
- **A program that changes from ordered to scattered** is seen when a large walk falls on one of the 2 counted walks of 18. If every walk
  is large, that is after 16 at most; if large walks are rare among small ones, after 9 on average.
- **The compiler keeps not all of AL-1's gain**: 4.1% slower than with AL-1's runtime, see above.

## Tests

- **New `runtime/test_pool_hist.c`**, 12 checks, ST and MT, in `runtime/test.sh`: what counts as in order, the turns of plain and counted walks,
  marks or none, a history per thread, 60 rounds of both kinds without growth. Five runtimes broken on purpose fail it (one of them hangs).
- `test_pool.c` and `test_pool_mt.c` check who marks what with lists that are in address order, so they now set `FMN_WALK_PLAIN` 0.
- `test_conc` and `test_rc` also with settings that make plain and marking walks take turns often.
- `runtime/test.sh`: 142 ok, 0 fail; clang has no ThreadSanitizer runtime on this machine (skipped, as before).
- Al2 and binary-trees with N = 16, 1 and 8 workers: ThreadSanitizer 0 reports. Al2 under ASan+UBSan+FMN_CHECK: only the main thread's two work
  stacks at the end, as with AL-2's runtime.
- **Light steps** with elmficAL1B: runtime 0 lines other than ok and skip, examples 435 ok, fbip 39 ok and 0 failures, t1a all ok.
- The job `al1b`: the steps of `al2` and examples, fbip, ex-rcsan, lib-rcsan, wasm.
