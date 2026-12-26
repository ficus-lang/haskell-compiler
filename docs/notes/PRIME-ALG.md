# PRIME-ALG: closing the source-level part of the prime gap

The two release gate programs are `countsplit` (`bench/gourdon`): Gourdon's prime counting and the
page-segmented sieve. This slice changes no compiler and no runtime: only their Firmiana source, plus
a stand-in that shows what the coming compiler work is worth. Binary `bin/elmficINTEG26`;
worktree `ficcus-haskell-compiler-mtm`, branch `perf/prime-alg` from `measure/mt` (MT-MEASURE).

Everything below is one thread unless it says otherwise, pinned with `taskset`, measured with
`perf stat -e instructions:u,cycles:u`. Instruction counts repeat to three figures; cycle counts on
this (busy) machine vary by up to 10 percent, so they are given from the better of two runs and the
timing job repeats each three times on a quiet machine.

## 1. The levels, and what the reference is

The reference is the user's Haskell (`arithmoiDevel/arithmoi`, branch `Gourdon-Counting-and-Sieving`,
HEAD 2199bfd), which our Gourdon was ported from. It is read only: the four modules it needs were
copied into scratch and built there, never into this repository. GHC 9.10.3, `-O2 -msse4.2 -mbmi`,
non-threaded (so the single-thread path `bigCount` runs; with `-threaded` and one capability it
still uses every processor).

| level | what | 1e16, one thread |
| --- | --- | --- |
| gate | the Haskell, GHC native code generator (`-fasm`) | 87.6 G instr, 23.5 G cycles, 4.98 s |
| target | the same, LLVM backend (`-fllvm`, opt/llc 15) | 54.6 G instr, 15.6 G cycles, 3.28 s |
| goal | primecount 8.6 (the distribution's) | 2.19 s (user's figure, quiet machine) |
| — | primecount 9.1 | 23.1 G instr, 7.2 G cycles, 1.58 s |

LLVM 15 and 23 are both installed; GHC 9.10 takes 15, so the target build needed no installation
(`-pgmlo /usr/bin/opt-15 -pgmlc /usr/bin/llc-15`). The LLVM build matches the user's "about
30 percent faster": 15.6 against 23.5 G cycles, and 65.6 against 99.1 G cycles at 1e17. Its gain is
register allocation, not better code shapes: the native build's hot loops reload their state from
the stack on every turn (`mov 0x600(%rsp),%r9` and the like), the LLVM build keeps it in registers.

## 2. Where our Gourdon loses, loop by loop

At 1e16 ours takes 105.4 G instructions and 25.2 G cycles, 5.28 s: 1.06 times the gate's time,
1.61 times the target's. By cycles: `cullD` 25 to 26 percent, `countAt` 24 + 8 percent,
`muChunks` 11 percent, `cullOne` 10 percent, `syncBlocks` 8 percent.

Compared instruction by instruction with the LLVM build's hot loops (disassembled from the same
program points):

* **Counted cull.** Ours runs 8 strided passes over the page, one per wheel residue, 33
  instructions per cull. The Haskell runs ONE pass with 8 culls per turn, from 64 kernels generated
  by Template Haskell: byte writes, literal masks, byte offsets worked out once per call, no range
  tests. That is the largest single difference and it is not something our source can express; it
  is H22 (`cull8`, dense kernels), not a source fix.
* **Query (`countAt`).** Ours is about 45 instructions, the LLVM build's query loop 41 including its
  division, and it uses `andn` (BMI) and a one-byte table lookup where we do a shift and a mask.
  So the query path is not where we lose; it is as good as the reference already.
* **Compaction (`muChunks`).** The Haskell unrolls the factor scan 4 times: 6 to 7 instructions per
  entry (`movzwl`, store, `xor`, `cmp`, `setl`, `add`). Ours takes one entry at a time with a range
  test: 12 to 14. A source-level unroll is possible here.

So of the 1.6x to the target, roughly: the counted cull about half, the compaction and the remaining
range tests about a quarter, and register pressure in the generated C the rest.

## 3. What this slice changed

**Page sizes that grow with their place in the sieve** (`Gourdon.Grades`, commit 855e5aca). Nearly
all the queries fall in the lowest pages, so `Gourdon.Split` used 16 KB pages everywhere to share
the work out; but a small page repeats the setup of every base prime. Now a page is the largest
power of two times 16 KB that is at most 512 KB and at most an eighth of the bytes below it. The
tables and the pre-cull pattern are built for the largest page and serve every size, so the pattern
covers 17 and 19 again.

1e16, one thread: 31.6 to 25.2 G cycles (−20 percent). At eight workers: 38.0 to 28.5 G cycles and
1.75 to 1.40 s. The fraction (4, 8 or 32) makes no difference beyond noise; 8 is kept.

**The page sieve pre-culls the primes to 83** (`Sieve.Presieve`, commit ff4bc261). The pattern held
7, 11, 13 and 17 only, because one period is the product of its primes. Now six groups of three or
four primes have a pattern each (the largest period 479 KB): the first is copied into the page and
the others are ORed in, and `repair` clears the bits of the primes themselves, which their own group
marks. `Sieve.Count.basePrimes` starts at the first prime above the pre-culled set.

Counting to 1e10: 61.6 to 52.0 G instructions (−16 percent), about 11.4 to 10.4 G cycles. Groups
past 83 cost more than they save (52.0 G at six groups, 52.3 at eight, 53.9 at eleven): each group
is another OR pass over the page, and `orWords` is a word read, OR and write with a range test.

## 4. What was tried and does not pay

* **Small primes in first level cache chunks.** The whole page (512 KB) is sixteen times L1, so
  each prime's pass reads it back from L2. Culling the primes below 16384/30 over 16, 32 or 64 KB
  chunks was 11.6 to 15.5 G cycles against 11.3 for the single tier: the per-chunk setup of each
  prime (`firstMultiple` is a remainder and a division) costs more than the cache traffic it saves.
  Worth revisiting only together with keeping each prime's next multiple between chunks.
* **Alpha (PT-4).** At 1e16 the default 14 is already at the optimum: 12 gives 26.0, 14 gives 26.3,
  16 gives 26.3, 8 gives 32.3, 20 gives 27.7 G cycles. At 1e17 the default 16.48 gives 114.8 and 21
  gives 112.4 (2 percent). The Haskell's fit transfers to our build; there is nothing here.
  `countsplit -a ALPHA LIMIT` was added so this can be re-checked after the cull changes.
* **Autovectorization.** Tested, not assumed. With `-O3` gcc vectorizes 3 loops of the whole
  program, all of them in the runtime, and none of the page sums: it reports "unsupported control
  flow in loop" for the range test's branch and "statement clobbers memory" for the `fmn_vector_set`
  fallback that every `Vector.set` carries. Removing the range tests (the stand-in) lets it
  vectorize one more loop. Zen 4 has vector population count, and `-mavx512vpopcntdq -mavx512vl`
  does cut instructions (105.4 to 98.8 G, and 86.6 to 80.5 G with the stand-in) but not cycles
  (26.7 to 28.4, and 22.9 to 23.1): the sums are short (8 words per block query) and the wider
  vectors do not pay for themselves. `-O3` as a whole is slower for the sieve, as MT-MEASURE found.
  Conclusion: vectorizing the page sums is not a lever; it would take a shape with no range test,
  no fallback call and a long trip count, and even then the gain is zero on this machine.

## 5. The stand-in for the compiler (`bench/prime-alg/standin.py`)

`standin.py IN.c OUT.c NAME...` makes every vector range test in the named generated functions true,
as if the compiler had proved it or hoisted it out of the loop. It is for measuring only: the
answers are compared with the unedited program's. For Gourdon, with the tests of the table and page
accessors and the counted cull hoisted:

| 1e16, one thread | instructions | cycles | time |
| --- | --- | --- | --- |
| ours now | 105.4 G | 25.2 G | 5.28 s |
| ours, range tests hoisted | 86.6 G | 22.9 G | about 4.8 s |
| gate (Haskell, native) | 87.6 G | 23.5 G | 4.98 s |
| target (Haskell, LLVM) | 54.6 G | 15.6 G | 3.28 s |

So the hoisted range test alone puts the Gourdon count level with the gate. For the sieve the same
edit is worth nothing (61.6 to 57.3 G instructions but 11.3 to 12.2 G cycles): its range tests are
predicted branches next to a dependent read-modify-write. The sieve's remaining gap is the cull
loop itself (17 instructions for one bit), which is the byte-OR and 8-culls-per-turn work of H22.
The sieve stand-in must leave `collectWords` alone: it ends its loop on an out-of-range read, so
removing that test makes it run off the page.

## 6. Where each program stands against its gate

| program | gate | ours now, 1 thread | ours now, 8 workers |
| --- | --- | --- | --- |
| Gourdon 1e16 | Haskell native 4.98 s | 5.28 s (1.06x) | 1.40 s |
| Gourdon 1e17 | Haskell native about 20 s | 25.0 s (1.25x) | — |
| sieve 1e10 | primesieve 0.53 s × 1.10 | 2.20 s (4.1x) | — |

Gourdon's gate is within reach: the hoisted range test is enough for 1e16 and most of 1e17. The
target (the LLVM Haskell) needs the counted cull as well. The sieve's gate is not reachable by
source changes: at 52.0 against 4.4 G instructions it is twelve times primesieve's instruction
count, and what is left is pre-sieving further (bounded, as section 3 shows), one-pass culling with
byte writes, and not re-deriving each prime's start per page.

## 7. What is left for the compiler, by gain

1. **Hoist or prove vector range tests** (H22 and the borrow work): Gourdon −18 percent
   instructions, −9 percent cycles, which reaches the gate. Nothing for the sieve.
2. **`cull8`: one pass, 8 culls per wheel turn, byte writes, constant masks** (H22-8): about half of
   the remaining gap to the target for Gourdon (`cullD` is a quarter of its cycles), and the only
   real lever left for the sieve.
3. **Unroll the factor scan 4 times** in `muChunks` (6 to 7 instructions per entry instead of 12 to
   14): about 5 percent of Gourdon. Can be done in the source once `cull8` lands.
4. **Less stack traffic in the generated C.** The LLVM Haskell's whole advantage over the native one
   is register allocation; our hot loops spill in the same way the native build does.

## 8. The timing job

`bench/prime-alg/job.sh`, queued as the held job `20261220-195301-prime-alg.job` from its own
detached worktree `ficcus-haskell-compiler-benchq-pa` at d205fffb, so that `perf/prime-alg` can move
on. Three rounds of: Gourdon 1e16 and 1e17 and the sieve 1e10 and 1e11, ours at 1 and 8 threads,
against the Haskell (native, LLVM, and native threaded at 8), primecount 9.1 and 8.6, and
primesieve 13. It builds the Haskell in scratch from the read-only folder and says so if LLVM 15 is
missing. `DRY=1 sh bench/prime-alg/job.sh` runs it small; that was done and every count was right.
