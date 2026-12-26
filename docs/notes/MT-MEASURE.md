# MT-MEASURE: where the time of the threaded prime programs goes

20 December 2026, branch `measure/mt` from integ/dec26 921cf155, `bin/elmficINTEG26`. Measurement only: the compiler and the
runtime are unchanged. Programs: `bench/gourdon` `countsplit` (Gourdon at 10^17, page sieve `-s` at 10^11), gcc -O2 -mpopcnt,
against `bench/ref/primes` primecount 9.1 and primesieve 13.0. Machine: 8 cores, 16 hardware threads, 5.1 GHz peak.

**Status of the numbers.** Every figure below is from ONE run on 20 December while other jobs used 1 to 5 cores. Instruction
counts and the traced order of the pieces do not depend on that load. Seconds, cycles and speed-ups do (20% between two equal
runs). The queued job `mt-measure` (`bench/mt/job.sh`) repeats them, three rounds, on a quiet machine, into `results/mt-measure/`.
All counts were right: 2623557157654233 and 4118054813 in every run.

## 1. Answers

- **Scaling.** Three things multiply. For Gourdon on 8 workers: idle workers x0.80, more cycles for the same instructions x0.70
  (about half of that goes away with one worker per core), lower clock x0.83: 8 x 0.80 x 0.70 x 0.83 = 3.7, and 3.6 was measured in that run. Idle workers come from the scheduler and are ours to fix.
- **16 workers bring almost nothing because of one rule:** an `await` of a process that has ENDED waits until that process's
  worker finishes what it is running. Past the first 24 pieces only about 8 pieces run at a time, whatever the worker count.
- **Per thread, Gourdon** needs 5x primecount's cycles: 3.1x code and algorithm at the same alpha, 1.28x our alpha, 1.21x
  division. SIMD is 2%, reference counting under 1%, range tests about 7%.
- **Per thread, the sieve** needs 4.3x primesieve's cycles: 1.6x is the inner loop (17 instructions a cull), 2.7x the algorithm.
- **H22's kernels** address the sieve's 1.6x. They do nothing measurable for Gourdon.

## 2. The worker count

`fmn_mt_workers_start` (`runtime/fmn_mt_work.h`), once, at the first spawn: `FMN_WORKERS` if set, else the online logical CPUs
minus one (15 here), at most 255. `FMN_TIME`, tcc and WASI force 0. So 16 can be set (`FMN_WORKERS=16`, checked). The loop thread
is extra; it does 0.35% of Gourdon's instructions. The default counts hardware threads, not cores, and ignores a CPU affinity mask
(`taskset`). No thread is pinned, and the kernel does put two workers on one core: with one CPU per core allowed, 8 Gourdon workers
took 170 G cycles instead of 201 to 210 G.

## 3. Counters

G = 10^9. "8 cores" = 8 workers, one CPU per core.

| program | threads | s | G instructions | G cycles | GHz | IPC | M L2 misses |
|---|---|---|---|---|---|---|---|
| Gourdon 10^17 | 1 (FMN_WORKERS=0) | 29.1 | 582 | 144 | 4.95 | 4.0 | 20 |
| | 8 | 7.8 to 8.1 | 582 | 201 to 210 | 4.1 | 2.8 | 44 to 49 |
| | 8 cores | 8.1 | 582 | 170 | 4.2 | 3.4 | 55 |
| primecount 10^17 | 1 | 6.7 | 89 | 29.9 | 4.5 | 3.0 | 6 |
| | 8 | 1.29 | 92 | 41.6 | | 2.2 | |
| | 16 | 0.98 | 92 | 47.4 | | 1.9 | |
| page sieve 10^11 | 1 (FMN_WORKERS=0) | 34.1 | 695 | 150 | 4.4 | 4.6 | 186 |
| | 8 | 6.8 | 695 | 194 | 4.0 | 3.6 | 1406 |
| | 8 cores | 6.0 | 695 | 174 | 4.0 | 4.0 | 778 |
| primesieve 10^11 | 1 | 7.7 | 50 | 34.9 | 4.6 | 1.4 | 132 |
| | 8 | 1.56 | 56 | 49.5 | 4.0 | 1.1 | 241 |

`perf_event_paranoid` is 2: user mode counting and `perf record` work, kernel time and perf's context switch count do not (the job
takes the switches from GNU time). With 16 workers our totals were those of 8 (trace: Gourdon 8.7 against 8.1 s, sieve 7.9 against
7.9 s), and primecount gained 1.3x from 8 to 16.

An IPC of 4 says that our loops keep a core busy, so a second thread on that core has little to use. "Hyper-threads hide memory
waits" holds less for this code than for primesieve (IPC 1.4). Do not expect 8x at 16 threads from scheduling alone.

## 4. Scaling: causes, ranked

**1. `await` of an ended process waits for a busy worker.** `fmn_conc_await_entry` (`fmn_mt_ops.h`) posts every await to the home
worker of the process. A worker reads its inbox only between turns, a turn is up to 64 steps (`FMN_MT_BUDGET`), and one step of
these programs is a whole piece of work. `Farm.inOrder` starts the next piece only when the oldest await is answered.
Seen in the trace at 16 workers (sieve): piece 9 ended at 187 ms on worker 9. Its await was answered at 451 ms, when piece 25 ended
on that worker, and piece 33 started at 451 ms, on worker 1. Pieces running at once, share of the time:

| run | 5 or fewer | 6 | 7 | 8 | 9 to 15 | 16 |
|---|---|---|---|---|---|---|
| sieve, 8 workers | 9% | 11% | 14% | 65% | | |
| sieve, 16 workers | 6% | 10% | 16% | 63% | about 2% | 2% |

A model of this rule (`bench/mt/trace.py`, fed with the one-thread times of the pieces) gives the same picture. Speed-ups by
scheduling alone, piece costs unchanged:

| | workers | today | inbox read after every piece | await answered at once | and any free worker takes the next piece (window 4N) | and no window |
|---|---|---|---|---|---|---|
| Gourdon | 8 | 5.95 | 5.97 | 6.39 | 7.28 | 7.68 |
| | 16 | 6.22 | 6.42 | 9.37 | 11.00 | 14.70 |
| sieve | 8 | 7.64 | 7.64 | 7.73 | 7.91 | 7.91 |
| | 16 | 7.76 | 7.76 | 14.99 | 15.67 | 15.67 |

These are ceilings, before causes 3 and 4. Reading the inbox more often does not help; the await itself must not need the worker.

**2. Pieces are pinned round robin** (`fmn_mt_place`), and Gourdon's pieces are very uneven: of 26592 pages of 16 KB, the first 8
hold 19% of the work and the first 24 hold 27%. Instructions per worker at 8 workers: 60 to 87 G, mean 72 G, so at best 6.6x; at 16
workers 28 to 57 G, at best 10x. Workers were idle 20% of the time at 8 and 60% at 16 (sieve: 9% and 52%).

**3. Two workers on one core** while other cores are free: +18 to 24% cycles (section 2; other jobs were running, so the quiet run
must confirm it).

**4. The clock and the shared cache**, not ours: 4.4 to 4.95 GHz on one thread, 4.0 to 4.2 on eight. The sieve's L2 misses grow
from 186 M to 778 M (8 cores) and 1406 M: two 512 KB pages do not fit a core's 1 MB L2 beside everything else.

**Not causes:** the serial part (tables before 30 ms, last terms 11 ms of 29 s), the merge (loop thread 2.0 G of 581 G
instructions), the crossing walk, the allocator and count updates (none above 0.5% in the profile).

## 5. The per thread gap: Gourdon

Cycles, one thread (perf record): counted culling `cullD` 23%, queries `countAt` 29%, plain culling 13%, the factor scan `muChunks`
10%, re-summing the block prefixes `syncBlocks` 9%, query loops 5%, page setup 4%, first multiples 4%.

| part | factor | evidence |
|---|---|---|
| code and algorithm at the same alpha | 3.1x | primecount built without SIMD kernels or its fast divider, `-a 16.48` (our alpha): 130 G instructions, 45.9 G cycles; ours 582 G and 144 G |
| alpha | 1.28x | ours is 16.5 at 10^17 (y = 7.65 M); primecount takes 51.5 (y = 23.9 M). primecount: 45.9 G cycles at ours, 35.9 G at its own |
| 64-bit division | 1.21x | primecount 35.9 G cycles with the divide instruction, 29.6 G with precomputed reciprocals. Ours: 3.5 G divisions, the divider busy for 31 G cycles (20%, overlapped with other work) |
| SIMD | 1.02x | primecount SSE4.2 build 29.6 G cycles, AVX-512 29.1 G |
| range tests | about 1.07x of the 3.1x | a scratch copy of the generated C without any: -15% instructions, -7% cycles at 10^16 |
| reference counting | under 1% | no dup or drop in the hot loops; `fmn_vector_own` 0.4% |
| cache misses | none | pages of 16 KB stay in L1 |
| popcount | none here | built with -mpopcnt. `fmn make` itself passes no such flag (`Native.hs`): 14% more instructions, about 15% more cycles |

The 3.1x: a counted cull takes 33 instructions and there is one per hit; a query takes about 45 (a multiply for `v / 30`, the wheel
lookup, two table reads, popcount); primecount's leaf loops were not compared step by step. Two compiler probes did NOT help:
testing a range with one unsigned comparison (more instructions, slower) and `-O3` (sieve 1.5x slower, Gourdon equal).

## 6. The per thread gap: page sieve

93% of the cycles are one loop, `Sieve.Cull.markStride`: 17 instructions and about 4 cycles for each of about 3.7 * 10^10 culls
(estimated with Mertens' sum). Of the 17: 4 are the range test, 3 a register spill, its reload and a jump, 4
build the word index and the mask. What replacing only this loop in the generated C gives (`bench/mt/variants.py`, 10^10, one core):

| loop | G instructions | G cycles | gain |
|---|---|---|---|
| today | 61.6 | 12.4 | |
| one range test before the loop, data pointer in a local | 38.6 | 9.7 | 1.27x |
| and a byte OR | 18.4 | 7.9 | 1.57x |
| and unrolled 8 times with literal masks (H22's `cull8`) | 11.6 | 8.0 | 1.54x |
| primesieve | 4.4 | 2.9 | 4.3x |

With unrolling the limit is the L2 cache, not the instructions. The remaining 2.7x is algorithm: primesieve ORs a pre-computed
pattern for the primes up to 163 (ours stops at 17, and the primes from 19 to 163 are about 40% of our culls), crosses off small
primes in chunks that fit L1, and has separate loops for medium primes. Smaller pages alone make ours worse (10^10: 128 KB 14.0 G
cycles, 32 KB 22.4 G; with the unrolled loop 11.6 and 25.1), because every prime pays its setup, a division included, on every page.

## 7. What H22 would address (docs/H22-DESIGN.md)

- **`cull8` (L2) and the hoisted range test (its question 6):** the sieve's 1.6x. Most of it comes from the byte store and the
  hoisted test; specialisation on the mask adds nothing until the pages are L1 sized.
- **Byte and word views of one page (H22-8):** needed for the byte store, since the page is a `Vector Word64`.
- **The dense kernels (L3, primes up to 127):** about a third of the sieve's culls. A longer pre-cull pattern does the same job
  with less code.
- **Gourdon:** nothing measurable (10^16 with the unrolled loop: 131 G instructions against 129 G). Plain culling is 13%, and a
  16 KB page gives few hits per prime and bit. Its counted culls are another loop, which H22 does not describe.

## 8. Fix slices proposed

| # | slice | expected | size |
|---|---|---|---|
| MT-F1 | **await without the home worker:** publish the exit value before the state (release), an ended process answers at once, else the waiter joins the record's list under a short lock | ceiling at 16 workers: sieve 7.8 to 15.0, Gourdon 6.2 to 9.4 | C 120 in `fmn_mt_ops.h`, `fmn_mt_deliver.h`, `fmn_conc_end`; TSan cases 150; 1 session, Opus review |
| MT-F2 | **a shared queue of processes that have not started:** idle workers take the next one; the home is fixed at its first step | Gourdon at 8 workers 6.4 to 7.3 | C 250, tests 200; 1 to 2 sessions, Opus |
| MT-F3 | `Farm`: window 4N in place of 24, and the first pages cut into parts | Gourdon at 16 workers 11.0 to at most 14.7 | Firmiana 150; half a session |
| MT-F4 | worker count from the affinity mask; an option to place workers one per core | up to 18% fewer cycles at 8 workers | C 60; small |
| PT-1 | range test and data pointer hoisted from loops with a variable step (extends RangeGuard) | sieve 1.27x | Haskell 250; 1 session |
| PT-2 | byte culling over the word page (after H22-8) | sieve 1.57x with PT-1 | Firmiana 60 |
| PT-3 | sieve algorithm: pattern up to 163, small primes in L1 chunks | a share of the remaining 2.7x | Firmiana 300; 1 session |
| PT-4 | alpha sweep for the Firmiana kernels, on a quiet machine | up to 1.28x (Gourdon) | Firmiana 10, one benchtime job |
| PT-5 | precomputed reciprocals for the leaf divisions (needs a 64 x 64 to high 64 bit multiply on Word64) | up to 1.2x (Gourdon) | kernel 60, Firmiana 100 |
| PT-6 | hardware popcount in `fmn make` (a run time test or target clones) | 1.15x for programs that count bits, without flags | C and Haskell 60 |

Order: MT-F1 first (small, and everything at 16 workers waits for it), then MT-F2, PT-4 and PT-1.

## 9. Files

`bench/mt/`: `job.sh` (the queued script; `DRY=1` checks it at small sizes), `build.sh`, `variants.py`, `trace.py`,
`src/PageTrace.fmn` and `src/TaskFarm.fmn` (countsplit with the start and end of every piece). Left from before the scope change of
rev 1012 and not part of the job: `src/PingPong.fmn`, `src/SpawnMany.fmn`, `hs/PingPong.hs`, `hs/SpawnMany.hs` (`MICRO=1 build.sh
DIR`); they give right sums at 0, 1, 8 and 16 workers. One unrepeated run: a spawn and await of a tiny process takes about 10 us with
workers and 0.3 us with `FMN_WORKERS=0`, against 0.4 to 0.7 us in GHC. That is the same posted await, plus a thread wake.
