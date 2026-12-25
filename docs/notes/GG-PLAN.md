# GG-PLAN: the page planner of the split Gourdon count

25 December 2026, `perf/gg-plan` from integ/dec32 c7e2ac924, built with `bin/elmficMTF2`, gcc -O2. Changes only in `bench/gourdon`.

## What was built

- `Gourdon.Plan`: the estimated cost of every unit of a page (D base primes, C1, C2 and A items, B). A page is cut into chunks of about
  total / (4 x workers), and no chunk is smaller than 3 x a page's cost before its queries (both as in GourdonT6.hs). Only pages that
  hold A queries are costed unit by unit; the total of the others is sampled from one page in 32. Costing every page held the loop
  thread 180 ms at 1e17 (7% of wall time).
- `Page.runRange`: units u0 to u1 (the Haskell's `runTask`). A range first plain-culls the base primes below it. `runPage` is unchanged.
- `Gourdon.Planned`: the chunked farm. The chunks of a page are added up, then `Count.merge` merges the page once, as the Haskell's
  merge does. One worker cuts nothing. `Gourdon.Split` is unchanged and is the unsplit reference.
- `countplan`: the count with these options and the unsplit one (`-u`); `-T` times the pieces alone.
- Constants: `planfit` times every stage of every page on one thread (1e14, 1e16, 400 pages of 1e17), keeping the least of three runs;
  `bench/gg-plan/fit.py` fits them. The largest pages are estimated within 1 to 3%. Graded page sizes kept.

## Tests

`bench/gg-plan/test.sh`, 108/0: 1e9 to 1e17 at 1, 2, 8 and 16 workers. Chunk targets: 4, 16 and 64 pieces per worker, plus one unit per
chunk (11478 one-unit chunks at 1e12). Also fixed pages, no window, and unsplit.

## Measurements

`bench/gg-plan/batch.py` under `gatelock.sh run -x`, load 1.4 to 2.3, 5 rounds rotated, medians.

| 8 workers | 1e16 ms | / Rust | MB | 1e17 ms | / Rust | MB |
|---|--:|--:|--:|--:|--:|--:|
| before (window 24) | 806 | 1.45 | 25 | 2436 | 1.09 | 41 |
| window: no limit | 609 | 1.09 | 27 | 2191 | 0.98 | 65 |
| **planner, window 24** | **560** | **1.01** | 26 | **2215** | **0.99** | 41 |
| both | 562 | 1.01 | 29 | 2238 | 1.00 | 66 |
| safe Rust | 557 | | 21 | 2245 | | 39 |

- Window, unsplit, 1e16: 24 819, 48 765, 64 749, 128 704, no limit 624 ms. At 1e17 every window from 48 up gives 2245 to 2259 ms.
- 8-worker cycles within 0.8% of before throughout; `-k 8` gains nothing.
- Longest piece (alone, one thread): 116 ms at 1e16, where the longest whole page took 493 ms; 499 ms at 1e17, against 1162.
- Added culling on the cut pages: +0.1% at 1e16, +0.8% at 1e17.
- One thread: `countprimes`' C equals the base's apart from local variable names. One worker, planner against before: +0.5% cycles at
  1e16 and +0.4% at 1e17, within the 1% limit.

## Findings

- The gate (1.10x safe Rust, 8 workers) is met at both sizes by the planner with the old window: 1.01 and 0.99. The window alone
  reaches 1.09 at 1e16 and needs 60% more memory at 1e17. Recommended: the planner, window unchanged.
- The gain is the schedule; the work is the same. At 1e17 cutting matters less: the largest page is below total / workers.
