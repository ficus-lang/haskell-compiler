# MT-F2: a shared queue of processes that have not started

25 December 2026, branch perf/mtf2 from integ/dec32 c7e2ac924, `bin/elmficMTF2`. Runtime only: `runtime/fmn_mt_shared.h`.

**Cause, confirmed.** `bench/mt` now traces countsplit's real, graded pages with their spawn times. Idle worker time at 8 workers:

| Gourdon | idle | while a spawned piece waited behind a busy worker | with the queue |
|---|---|---|---|
| 1e16 | 40% | 57 to 59% of it | 33%, 0% of it |
| 1e17 | 24% | 82% of it | 10%, 0% of it |

The rest is `Farm`'s window: 24 pieces, merged in order, and three of the first pages take 0.3 to 0.5 s.

**Design.** A spawn's item goes to one queue, oldest first. A worker with nothing to run takes the next one and is its home from then on.

- *Order, kill.* What is sent to an unstarted process, a kill too, is kept with it. The taker sets the home under the same mutex, makes the
  process, delivers what was kept, and only then reads its inbox. A process killed before its start never makes a step.
- *Fairness.* A worker that always has work takes a process after 64 steps with one waiting.
- *Balance*. Of 65 servers that block at once, 58 settled on the first worker awake. A worker with more living
  processes than another leaves a process to the others for 0.25 ms. Now 9, the best possible.
- *Wakes.* One worker is woken at a time; it wakes the next. Without this, small spawns were 15 to 20% slower than before.
- *End.* Queued processes count as busy; a stop drops them after the join.

**Switch.** `FMN_MT_PIN=1` in the environment of the program: the round robin of before. One worker alone uses its inbox as before
(`FMN_MT_PIN=0` forces the queue).

**Speed.** Medians, interleaved under the gate lock, 3 to 20 rounds.

| program | workers | off ms | on ms | wall | cycles | on against safe Rust |
|---|---|---|---|---|---|---|
| Gourdon 1e16 | 8 | 903 | 804 | 0.890 | 0.995 | 1.444 |
| Gourdon 1e17 | 8 | 2830 | 2435 | 0.861 | 0.996 | 1.074 |
| page sieve 1e10 | 8 | 218 | 214 | 0.984 | 0.994 | 1.054 |
| binary-trees 21 | 8 | 556 | 553 | 0.995 | 0.999 | |
| spawn 200000 | 8 | 537 | 410 | 0.763 | 0.785 | |
| Gourdon 1e16 | 1 | 3552 | 3569 | 1.005 | 1.003 | 1.002 |
| Gourdon 1e17 | 1 | 14762 | 14746 | 0.999 | 0.999 | 0.988 |
| page sieve 1e10 | 1 | 1147 | 1156 | 1.009 | 1.005 | 1.093 |

Off is the new binary with the switch. Open: against the old runtime, binary-trees takes 1.9% more cycles, queue on or off, over six code
offsets. The instruction count and the five hot functions are the same (one differs in alignment padding); cause not found.

**For GG-PLAN.** Scratch copies, 8 workers, queue on: 1e16 721 ms with window 64, 604 ms without a limit (1.08 times Rust); 1e17 2192 ms at 64
(0.97 times). `bench/gourdon` is unchanged.

**Tests.** `firmiana-tests/mtf2`, gate step `mtf2`: seven programs at 1, 2, 8 and 16 workers under O2, TSan, ASan+UBSan and FMN_CHECK, with and
without delays: 0 failed. Without the fairness rule, the balance rule or the kept items they fail.

**Limit.** A started process never moves, so ones that become busy later can still share a worker.
