# GG-PLAN: the page planner of the split Gourdon count

25 December 2026, branch `perf/gg-plan` from integ/dec32 c7e2ac924, built with `bin/elmficMTF2` (the shared queue), gcc -O2. Ficus code
in `bench/gourdon` only.

## What was built

- `Gourdon.Plan`: the units of a page (the D base primes, the C1, C2 and A items, then B), their estimated cost, and the cut of a page
  into chunks of about total / (k x workers), k = 4 as in GourdonT6.hs. A chunk's cost includes the plain culling of the base primes
  below it. As in the Haskell, no chunk is cut below 3 x what a page costs before its queries.
- `Page.runRange`: units u0 to u1 of a page, the Haskell's `runTask`. `runPage` is unchanged.
- `Gourdon.Planned`: the chunked farm. The merge adds up the chunks of a page (their factor and increment entries belong to different
  base primes; only the last chunk gives survivors and B), then merges the page once with `Count.merge`, as the Haskell's `mergeLoop`.
  At one worker nothing is cut. `Gourdon.Split` is unchanged; it is the unsplit reference.
- `countplan` (`src/CountPlan.fic`): `-w` window (0: no limit), `-k`, `-m` (the floor; 0 lets tests cut every unit apart), `-u`
  unsplit, `-f` fixed pages, `-l` the plan, `-T` each piece alone and timed, `-W` the planner's worker count.
- `planfit` (`src/PlanFit.fic`) times every stage of every page (or groups of units) on one thread; `bench/gg-plan/fit.py` fits the
  constants. Data: 1e14, 1e16 and the first 400 pages of 1e17, with the least of three runs per page and stage (single runs had
  preemption spikes). The largest pages are estimated within 1 to 3%. Per query, in ns: D1 1.7, D2 10.5, C2 2.9, A 2.9. The graded page
  sizes are kept.

## Tests

`bench/gg-plan/test.sh`: 108 of 108 right. It covers 1e9 to 1e17 at 1, 2, 8 and 16 workers, chunk targets 4, 16 and 64 per worker,
every unit a chunk (11478 one-unit chunks at 1e12), fixed pages, no window, and unsplit.

## Measurements

`bench/gg-plan/batch.py` under `gatelock.sh run -x`, 5 rounds rotated (3 at one worker), medians. Load 1 to 4.5.

| 8 workers | 1e16 ms | / Rust | 1e17 ms | / Rust | 1e17 peak MB |
|---|--:|--:|--:|--:|--:|
| before (window 24) | 802 | 1.45 | 2412 | 1.08 | 41 |
| window: no limit | 610 | 1.10 | 2196 | 0.98 | 66 |
| planner (window 24) | 576 | 1.04 | 2346 | 1.05 | 91 |
| both | 581 | 1.05 | 2342 | 1.04 | 116 |
| safe Rust | 552 | | 2242 | | 38 |

Window, unsplit, 1e16: 24 822, 48 767, 64 751, 128 711, no limit 616 ms. At 1e17 every window from 48 up gives 2.2 s. Peak memory grows
from 25 to 27 MB at 1e16 and from 42 to 65 MB at 1e17.

Pieces, one thread, planned for 8 workers:
- 1e16, k 4: 279 pieces, longest 112 ms (whole page: 491); k 8: 57 ms.
- 1e17, k 4: 878 pieces, longest 480 ms (whole page: 1157).
- The added culling cannot be measured: pieces of the cut pages 1182 ms against 1180 whole (1e16), 4232 against 4225 (1e17).

One thread: `countprimes`' C equals the base's apart from local variable names. One worker, cycles against before: +0.2% at 1e16 and
+0.7% at 1e17 for the planner, both inside the 1% limit.

## Findings

- Gate (1.10x safe Rust, 8 workers): met at both sizes by the planner (1.04, 1.05) and by both together. With no window limit alone it
  is met at 1e17 (0.98) and only just at 1e16 (1.104).
- At 1e17 cutting does not help. The largest page (1.16 s) is below total / workers (1.85 s), and cut pieces cost +1 to 2% cycles and
  2 to 3x the peak memory. The planner should cut only where a page is above about total / workers (see the k sweep below).
