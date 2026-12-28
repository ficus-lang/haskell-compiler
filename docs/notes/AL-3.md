# AL-3: scattered class lists go back to address order, 27 December 2026

Branch `perf/al3` from integ/dec37b d86807156. Runtime only (`fmn_pool.h`, `fmn_rt.h`, `fmn_mt_drop.h`, `fmn_mt_hist.h`, new `fmn_mt_look.h`).

## The cause

`bench/morphic/nql` (13 queens, one core) took 2.14, 6.22 and 29.5 G cycles at 1, 2 and 5 repetitions with the same instructions for each. One
repetition does 1.64 million drop walks of 2.5 objects on average and none over 13. AL-1 marks cells in the page bitmaps only in walks of over
4096 objects, so it never acts here. 3.43 of 4.06 million cells stay on one class list, last freed first. Neighbours on that list that are far
apart in memory, after repetitions 1 to 5: 81, 94, 97, 98, 99%.

Koka's allocator (mimalloc) has a free list for each 64 KB page. A freed cell goes to its own page's second list, which is used only when the
page's first list is empty, so allocations stay in one page. The price is finding the page at every free.

## The rule

Every `FMN_LOOK_WALKS` = 131072 walks the class lists are looked at. A list of at least `FMN_LOOK_CELLS` = 4096 cells whose first 256 are out of
order (over 1 step in 16 is far) goes as a whole into the page bitmaps, from where the list is refilled in address order, as in AL-1. Pools of
fewer than `FMN_LOOK_SLABS` = 4 slabs (4 MB) are not looked at. `-DFMN_LOOK_WALKS=0` is AL-1c.

- One counter, `fmn_walk_left`, serves this and the history of AL-1b (1 while there is one). A look that moves a list ends the plain walks.
- MT: a thread marks only cells of its own slabs. Other cells stay on the list; after 256 of them the rest of the list stays too.
- Cells in the bitmaps are used for their own class only: a page keeps its class to the end, also when it is empty (REV-3, ALLOC-REVIEW.md).

## Why these numbers

| tried | result |
|---|---|
| a budget of 4096 objects over several walks | nql good; instructions of cfold +13%, unify +4.7%, lisp +3.9%: rejected |
| a look every 16384 walks | own source +2.4% instructions, +4.2% cycles: it counts long cold lists too often |
| a limit of 2 slabs or of 1 (`FMN_LOOK_SLABS`; the two measure alike) | cfold 30 and cfold 100: -6.9% and -8.7% cycles, +1.32% and +1.75% instructions; no other program loses. Not worth it (the rule asked 15%): the limit stays 4 |

## Measurements (old = elmficINTEG37e's runtime; gcc -O2, one core, `FMN_WORKERS=0`)

| nql | cycles, G | | instructions | cache misses, M |
|---|--:|--:|--:|--:|
| 1 repetition | 2.14 to 2.33 | +8.9% | +1.6% | 1.5 to 2.5 |
| 2 | 6.22 to 4.93 | -20.7% | +2.3% | 11.8 to 6.8 |
| 5 | 29.5 to 12.4 | -57.9% | **+2.6%** | 77.6 to 17.5 |

Repetitions 2 to 5 cost 1.09 times the first (aim: at most 1.3). Memory is equal (97.8 MB). **Over the limit of 2% instructions**: nql at 2 and
5 repetitions. That is the work of moving the cells.

- nqueens_functional: cycles -20.5%, instructions +0.4%. Other programs: instructions -2.2 to +0.24%. Cycles with 24 layouts: -3.4 to +1.1%, lisp +1.3 to +1.9%.
- **parse_json: +2.9 to +4.4% cycles** in four runs (spread 7 to 15%), with 0.7% fewer instructions. Without looks it is +2.2%, so a part is
  the changed code in `fmn_free_slow` and a part the looks. Not repaired.
- Own source (self-hosted compiler): cycles -3.2%, instructions +0.84%, 61.7 to 59.8 s, peak 873 and 870 MB, the C written is identical.

## Tests

- `runtime/test_pool_look.c`: ST, MT, without counts, string views, gcc, clang, tcc, ASan, TSan (gcc). Eight runtimes broken on purpose all fail it.
- `firmiana-tests/al3/nql.py` (step `fbip`): nql with 5 repetitions; the free cells on the class list are at most 1/5 of all cells
  (11% now, 85% without looks). A counter, no time.
- nql under ASan, UBSan and `FMN_CHECK`, `FMN_DROP_ALL`, `FMN_NO_POOL`; al2 and binary-trees at 1 and 8 workers with a look at every second
  walk under TSan, `FMN_DROP_ALL`, `FMN_NO_POOL`: right output. ASan reports only leaks known from the base.
- `firmiana-tests/al3/stress.sh`: the MT loop for the job. `identity-expect.txt` has the RUNTIME line: only the runtime text differs.

## What it does not do

A program that frees only single cells inline, without a drop walk, never looks. A pool under 4 MB stays scattered.
