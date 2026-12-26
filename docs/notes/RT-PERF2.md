# RT-PERF2: five measured runtime improvements (perf/rt2, from c7768bc0 = elmficINTEG27b)

Binary: elmficRTPERF2. cycles:u / instructions:u, `perf stat`, pinned to one cpu, minimum of 5 runs, gcc -O2, repros in bench/outliers3 and
bench/notes/PERF-OUTLIERS.md (regex-start). Output of every repro equals the one before.

| # | change | repro | before | after |
|---|---|---|---|---|
| 1 | `fmn_modby`: positive power of two takes `x & (m-1)` (equal to the floored formula for every x) | modby-power | 742M / 510M | 360M / 360M |
| 2 | `fmn_vector_slice` inline: from 0, one owner, no descriptor, no move to a smaller block | slice-unique | 790M / 4035M | 586M / 1735M |
| 3 | `fmn_live_objects` / `fmn_total_allocs` only with FMN_STATS, FMN_DROP_ALL, FMN_SITES, FMN_UNBOX_CHECK, FMN_COUNT_OBJECTS | tree-drop | 774M / 2610M | 775M / 2466M |
| 4 | `List.reverse` is a kernel: cells with one owner are relinked, from the first shared cell on the rest is copied | list-reverse | 483M / 1783M | 342M / 1006M |
| 5 | regex: table of the bytes that can start a match, class masks, ASCII test in `fmn_re_step` | regex-start | 1137M / 4874M | 252M / 1228M |

## 1 modBy
Other moduli (100M calls): non power of two small 1747M/1694M, large odd 1501M/1504M (+0.16%), negative moduli 2017M/2022M (+0.26%),
irregular mix 1634M/1302M, alternating 1570M/952M, all powers of two 1646M/402M. No loss above 2%, so the path stays.
Test: runtime/test_rt2_modby.c (powers of two and their neighbours, negative x, INT64 extremes, random x, against the old formula).

## 2 slice
The fast path needs `rc == 1` (FMN_MT: FMN_RC_READ), `desc == NULL`, `0 <= to <= len`, and `cap <= 64 || to*4 >= cap` (a vector that would
shrink to a quarter of its block goes to `fmn_vector_slice_gen`, which moves it). Test: runtime/test_rt2_slice.c, 6048 cases against `_gen` (ST and MT).

## 3 counters
Readers found: fmn_host_rx.c (only under FMN_STATS), the shutdown report of fmn_rt.h (FMN_STATS, FMN_DROP_ALL), FMN_UNBOX_CHECK (Program.hs),
FMN_SITES (MtSites.hs, Values.hs), the runtime tests (now define FMN_COUNT_OBJECTS first). The gates' leak checks run with FMN_STATS ("live 0")
or FMN_DROP_ALL. The text `fmn_live_objects++; fmn_total_allocs++;` is kept verbatim for the patch tools of firmiana-tools (p1_bench, t5, wasm size).
As the brief for OUTLIERS-3 said, the counters alone do not change the cycles of tree-drop (instructions -5.5%); they open the way to the next steps.
Test: runtime/test_rt2_count.c (counting on or off by flag, MT too).

## 4 List.reverse
New kernel `elm/core:List.reverse` (signature `o`), key = class of the elements, `fmn_list_reverse(l, sizeof cell, nptr)` in runtime/fmn_list.h.
Unique cell = count 1 (FMN_MT: local and 1): its tail is turned back. First shared cell: copy the rest (elements counted again), give up one count
of that cell, the cells behind it are not touched. Without -DFMN_RC nothing is unique and nothing is dropped (first version took every cell as unique
in the `--no-rc` build of the examples: `lists` printed `sum: 1`; test_rt2_norc.c). The compile time evaluator knows the kernel (cte case C03Data).
The List.reverse clones left the mono listings of the examples (firmiana-tests/expected/*.mono, regenerated; only clone numbers and the kernel call change).
Identity gates that compare generated C of programs with List.reverse change by design.
Test: runtime/test_rt2_reverse.c (3 cell layouts, lengths 0 to 7, shared at every cell, shared tails, static list, MT shared list; ST, MT, ASan).

## 5 regex
The table (256 bytes, header 7 -> 72 words per compiled regex) lists the first bytes of a match, found by a walk over the instructions that
consume nothing (fmn_regex_first.h); when a match can be empty, or a lookaround, a back reference or an unknown instruction is reached first,
there is no table and the search is as before. A non-ASCII position is only tried at the start of a character. CLASS has 4 mask words for ASCII
(negation and ignore case applied); CHAR, ANY, CLASS test an ASCII byte directly in `fmn_re_step`.
Test: runtime/test_rt2_regex.c compares 418538 random patterns and subjects (alternatives, classes, negated classes, ignore case, multiline, lookahead,
back references, empty matches, non-ASCII text) with the engine of c7768bc0 (renamed copy test_rt2_regex_ref.h) in one process; two cases skipped
(the step budget of either engine ran out). Mutants of the new code (ANY high bytes, BOL/EOL not followed, inverted class mask) fail the test.
test_regex.c and firmiana-tests/regex/re_driver.c include fmn_regex_first.h after fmn_regex.h (the compiler embeds both, in that order).

## Proposed changes to the shared files (not applied)
- Decisions: 2026-12-21 RT-PERF2: items 1 to 5 above; List.reverse is a kernel; counters only in FMN_STATS-like builds; regex header 72 words.
- Checklist: nothing to tick.
