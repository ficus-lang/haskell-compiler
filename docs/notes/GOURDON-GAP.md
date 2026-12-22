# GOURDON-GAP: where Gourdon's cycles go, against the Haskell built with LLVM

Analysis only. `countsplit` from `elmficPT1` (407fd743), gcc -O2, one thread, against the user's Haskell in
`bench/ref/primes-hs/gourdon-llvm15` and `gourdon-ncg` (one capability: `bigCount`). Variants interleaved, 5 or 7 rounds, under the
exclusive gate lock, load 1.1 to 1.6 (4.0 once). Scripts: `bench/gourdon-gap/`.

## 1. Same work

Same alpha (12.83 at 1e16), largest page (512 KB), block counts, query form and compaction; ours also grows its pages from 16 KB.
Both make **0.68 G divisions** (one per query) and 0.05 G branch misses.

## 2. What the cycles wait for (1e16)

| | ours | LLVM | NCG |
|---|---|---|---|
| cycles | 23.7 G | 14.8 G | 20.4 G |
| instructions / ops | 90.9 / 92.8 G | 47.2 / 49.8 G | 73.3 G |
| loads, stores | 19.0, 5.4 G | 8.9, 2.7 G | 21.4, 4.7 G |
| L1 misses filled from L2 | 1.13 G | 0.48 G | 0.60 G |
| loads blocked by a store | 0.59 G | 0.04 G | 0.44 G |
| retiring / backend memory | 64.5% / 16.6% | 56.1% / 26.6% | 60.4% / 24.5% |

Ours is not stalled more: 3.8 instructions per cycle (LLVM 3.2). The gap is work, plus the cull's misses (85% of ours). A cut gains
only on the latency chain or the load/store ports; PT-1's compares and branches were on neither, hence 3% for 12%.

By function, ours / LLVM: counted cull 6.5 / 3.5 G; queries, compaction and sums 16.4 / 10.6 G (`countAt` alone 24% of ours).

## 3. Causes, each proved by a hand edit

G cycles saved at 1e16, median (range), against the unedited program in the same rounds: 23.82 (23.75-24.09), or 24.00
(23.71-24.22) in the second run. Every edit leaves the count unchanged.

| cause | edit | 1e15 | 1e16 | kind |
|---|---|---|---|---|
| counted cull: word read-modify-write with variable shifts, the block count through `update` and its lambda, cursors spilled (byte stores alias everything) | one pass, 8 culls per wheel turn, byte `or`, literal masks, cursors in registers (`cull1c`) | -13.2% | **-3.2** (20.64, 20.51-20.64) | H22-8 |
| of which: 8 passes with the same tight code (`cull8b`) | | -10.3% | | generated code |
| of which: one pass, word ops (`cull1w`) | | -8.2% | | |
| `countAt` not inlined into the query loops; View passed through the stack | `always_inline` on 5 functions (`inl`) | -4.5% | **-1.13** (22.87) | generated code |
| compaction one entry at a time with a test | unrolled 4 times, no test (`comp4`) | -4.7% | **-1.66** (22.34) | program (H22-8 too) |
| the three together (`all2`) | | -22.6% | **-5.51** (18.49, 18.45-18.66) | |
| `aLoop` divides Int (signed `idiv`, two tests); the Haskell divides Word64 | unsigned divide when both are >= 0 (`all2u`) | -6.7% after all2 | **-1.43** after all2 (17.06) | program, or generated code with a sign fact |
| the two bounds tests per query (`prefixAt`, `wordAt`) | removed (`all2q`) | -5.2% after all2 | **-1.06** after all2 (17.43) | generated code; needs the checked fact decided against in PT-1 |
| all of them (`all3`) | | | **16.27** (16.26-16.32), first run | |

In the same rounds: LLVM 14.82 (14.77-14.88), NCG 20.53. `all3` is **1.098 times LLVM**.

Not causes: `-march=native` (+2% at 1e15), division count, branch misses, the runtime (under 0.2 G).

## 4. What is left

About 1.45 G against LLVM: `syncBlocks` 1.56 G against about 0.6 G (its loop is already 5 instructions per block and waits on its loads; the LLVM figure is the
block that looks like `syncBlkB`), `page` and `cullOne` 1.2 G, and about 20% more instructions per query (50 against 41).

## 5. Can 17.2 be reached?

Yes: 16.27. Without the two edits that need decisions (unsigned division, the query's tests) it is 18.49, 1.25 times LLVM.
Either one brings it to 17.1-17.4, about at the target; both are needed for a margin.

By owner:

- **H22-8:** the counted cull (-3.2 G). The tight code alone gives most of it; one pass and byte writes add the rest.
- **Generated code:** inline small leaf functions (or pass the View's fields, not the struct) (-1.1 G); an unsigned divide where both
  sides are proved non-negative (-1.4 G); `restrict` or byte stores that do not alias the loop's state.
- **Program:** unroll the compaction 4 times (-1.7 G); divide Word64 in `aLoop` as the Haskell does (the same -1.4 G, no compiler
  change).
- **Decision:** the query's two bounds tests (-1.1 G) need the fact that PT-1 left out ("countAt stays as it is").
- **Runtime:** nothing.
