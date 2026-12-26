# AL-1c: plain walks only after 16 verdicts in a row, 25 December 2026

Branch `perf/al1c` from integ/dec32 c7e2ac924, with the last commit of perf/al1b. Runtime only (`fmn_pool.h`, `fmn_mt_hist.h`). AL-1b.md explains the
history of the large walks and why it cost the compiler 4.1%: 149 verdicts "in order" among 3177 "not" let a quarter of its large walks go unmarked.

## The rule

`fmn_walk_run` counts the large walks judged in order since the last one that was not. Plain walks begin at `FMN_WALK_RUN` = 16 of them. It
**starts at 15**, so in a program (or a thread) that has never had a large walk out of order, one is enough, as in AL-1b. A walk
judged in order before the 16th marks its cells like the others. `-DFMN_WALK_RUN=1` is AL-1b.

## Why 16, and why only after a walk out of order

Verdicts with every large walk judged:

| program | large walks | in order | longest run |
|---|--:|--:|--:|
| the compiler, writing its own C | 4430 | 463 | 10 |
| bintree | 678 | 678 | 678 |
| binary-trees, 1 worker / 8 workers | 1362 | 1362 | 1360 / 170 in each |
| scatter-mt, cross, pool-scatter, rbtree, rbtree_ck, cfold100 | 10 to 100 | 0 | 0 |

The compiler's runs: 226 of one, 41 of two, 22 of three, 3 of four, 10 of five, one each of 8, 9 and 10. With the number switched at run time in one
binary its marked cells are 130.8 million at 2, 151.5 at 4, 166.4 at 8 and 175.0 if it never goes plain. More than 10 gives all of them; 16 leaves a margin.

A run of 16 from the start fails on bintree: +2.1% instructions, +3.0% cycles with aligned functions, the same at 8 and 12, since its
small walks are counted until enough large ones have passed. With the start at 15 its instructions are those of AL-1b. The compiler's first
verdicts are all "not", so the start makes no difference to it.

## The compiler's own time

As in AL-1b.md (C of CR-4's stage 1, gcc -O1, under the exclusive gate lock), 5 interleaved rounds, medians. The C written is equal in all runs.

| runtime | G cycles (min .. max) | G instr. | s wall | peak MB |
|---|--:|--:|--:|--:|
| AL-1 | 531.3 (525.4 .. 537.7) | 868.3 | 109.3 | 2036 |
| AL-1c | 539.4 (538.2 .. 540.6) | 881.1 | 110.8 | 2036 |
| change | +1.5% | +1.5% | +1.4% | 0% |

**Limit 2%: met, narrowly.** AL-1's runs spread by 2.3%; best against best it is +2.4%. What is left is the test and the call in each of 1.8 billion walks.

## The benchmark programs against AL-1b

`firmiana-tests/al1b/bench.py`, 9 interleaved rounds, G cycles, medians. Instructions are within 0.1% in all but cross at 8 workers (-0.4%).

| program | workers | AL-1b | AL-1c | change | the same, functions aligned |
|---|--:|--:|--:|--:|--:|
| bintree | ST | 0.737 | 0.731 | -0.8% | +0.3% |
| binary-trees | 1 | 4.804 | 5.005 | **+4.2%** | +0.1% |
| binary-trees | 8 | 6.218 | 6.379 | **+2.6%** | +0.1% |
| pool-scatter | ST | 1.877 | 1.896 | +1.0% | -0.2% |
| scatter-mt | 1 | 9.243 | 9.207 | -0.4% | -0.0% |
| scatter-mt | 8 | 11.934 | 11.909 | -0.2% | +0.2% |
| cross | 1 | 11.900 | 11.847 | -0.4% | -0.2% |
| cross | 8 | 17.967 | 18.142 | +1.0% | -2.2% |
| rbtree | ST | 2.330 | 2.550 | **+9.4%** | -1.2% |
| rbtree_ck | ST | 3.825 | 3.829 | +0.1% | +0.1% |
| cfold100 | ST | 1.846 | 1.843 | -0.1% | +0.3% |

**Limit 2%: met by every program with `-falign-functions=64` in both builds, missed by three cells of the default builds** (binary-trees at 1 and
8, rbtree). The instructions are equal there, so it is where the few bytes more in `fmn_free_large` move the functions after it, as in AL-1b.md. Every
change of the runtime can do this. Passing `-falign-functions=64` in `fmn make` might end it; not tried on the suite.

## Tests

- `runtime/test_pool_hist.c`, 6 checks more: one is enough at the start; fewer than 16 mark; one out of order starts the count again; the 16th is
  plain; a sampled walk in order goes on, one out of order needs 16 again. Three runtimes broken on purpose failed the first form of it.
- `runtime/test.sh`: 142 ok, 0 fail; clang has no ThreadSanitizer runtime here (skipped, as before).
- Al2 and binary-trees at 1 and 8 workers with small limits: ThreadSanitizer 0 reports; Al2 under ASan+UBSan+FMN_CHECK only the known two work stacks of the main thread.
- Light steps with elmficAL1C: runtime, examples (439 ok), fbip (49 ok, 0 failures) and t1a pass.
- The job `al1c`: the steps of `al1b`, with `firmiana-tests/al1c/stress.sh`.
