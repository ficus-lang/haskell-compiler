# T1c-m: the MT runtime variant, measured (no threads)

10 Dec 2026, branch `perf/t1cm` (ficus 47a468e6 + `docs/t1c-refresh`), binary `bin/elmficMT0`. Slice T1c-m of
`docs/T1C-REFRESH.md` section 8; decisions of its section 9 as accepted (rev 620).

## What was built

- `runtime/fmn_mt.h`: the MT variant as **sections**, each replacing one block of `fmn_rt.h` or `fmn_vector.h` under
  `#ifndef FMN_MT / block / #else / section / #endif`. Sections: sticky statics (`FMN_IMMORTAL` = `FMN_SHARED | FMN_STICKY`),
  `FMN_TLS`; per thread live count; the pool (per thread free lists, bump, slab chain, 1 MB aligned slabs whose header names the
  owner heap, remote list as a lock-free stack drained when a class list is empty); `fmn_alloc`; `fmn_free_obj` (owner test,
  remote push); `fmn_dup` / `fmn_drop` / `fmn_drop_shared` with the signed tests of T1-D9 and `fmn_excl_reclaim` (T1-D10, out of
  line); the drop stack per thread; `FMN_RELEASE_CHILD` and `fmn_free_slow` with PERF-free's chain fast path and the flag test per
  child; `FMN_VECTOR_UNIQUE_AT` / `_ROOM` and `fmn_vector_own` (HOIST's entry) with the exclusive rule.
  `-DFMN_MT_ADOPT` (measurement switch): no owner test, a cell goes on the freeing thread's lists.
- `Firmiana.Mono.MtPatch`: with `FIRMIANA_MT=1` the compiler applies the sections to the prelude and the vector runtime. Without it the
  text is untouched. `runtime/mt_patch.py` applies the same rule for the runtime tests.
- `runtime/fmn_mt_cross.h` (not emitted yet): the crossing walk of T1-D8 (`fmn_cross`: moves count-1 nodes, marks the rest shared)
  and an Erlang-style tree copy (`fmn_deep_copy`), for the measurement.
- `runtime/test_mt.c` (+ `test_mt.expected`, step in `runtime/test.sh`): counts, sticky statics, exclusive rule, walk and copy on the
  T1 shapes (live 0 after each), remote free from a second pthread and the owner's drain. gcc and clang, also under ASan+UBSan.
  With `-DMT_BENCH` it prints the rows below.
- `firmiana-tools/t1cm_bench.py`: identity checks and the off / on / adopt timing.

## Identity

On every measured program: the C of `elmficMT0` without `FIRMIANA_MT` is byte-identical to `elmficHead`'s (the stamp included), and
the `FIRMIANA_MT=1` C preprocessed without `-DFMN_MT` equals `elmficHead`'s preprocessed C. Outputs of off, on and adopt agree.

## Slowdown, single thread (run 3; median of 7 alternating runs, nice 10, cores 2-3, gcc -O2; load 4.0 before, 3.4 after)

| program | off ms | MT | MT, adopt |
|---|---|---|---|
| bintree | 185.9 | **+16.1%** | **+8.6%** |
| sievestream | 44.4 | −2.6% | +0.3% |
| sievepq | 28.7 | +3.8% | −0.2% |
| wordfreq | 112.3 | +4.3% | +1.5% |
| mandel | 83.4 | +1.2% | +1.1% |
| nbody | 293.5 | −1.7% | −2.4% |
| fannkuch | 793.3 | +1.8% | +0.7% |
| spectral | 36.2 | +7.7% | +7.0% |
| gourdon -s 1e9 | 219.2 | +5.7% | +2.1% |
| gourdon 1e12 | 25.3 | −0.3% | 0.0% |
| fannkuch_vec | 200.4 | +2.8% | +0.6% |
| hamnth 1e7 | 71.4 | +2.1% | −2.0% |
| list chain range | 167.0 | +1.9% | +2.5% |
| list chain mapfold | 125.9 | **+8.5%** | +5.6% |
| list chain fold | 125.2 | +7.8% | +7.4% |
| **compute group (15), median / worst** | | **+2.8% / +16.1%** | **+1.1% / +8.6%** |

Startup group (under 5 ms: fibonacci, hamheap, hamming, hamvec, sieve_user; the suite's 16 names are 13 sources) is noise
(−22% to +12%). Run-to-run noise on this loaded machine is about ±3% (gourdon −6.6% in run 1); instruction counts
(`perf stat`) were used to find causes.

Threshold 3% median: **met** (compute group, both variants). Threshold 8% worst: **not met** (bintree +16.1%; with adopt +8.6%;
mapfold +8.5%).

Causes (instructions, bintree, off 3.21 G): count tests +5.6%, TLS +1.5%, owner test per free +7%. The exclusive rule's reclaim
inlined into `fmn_vector_own` cost fannkuch_vec +14% instructions; out of line (`FMN_COLD`) it costs ~0 (run 1: +14.3% wall,
run 3: +2.8%). Making the per-child release out of line too cost bintree +12%, so only the reclaim is cold. spectral's +7%
is the dup and drop of the tree node in every `Array.get` (`f18_get`): the count test itself.

## Crossing walk against deep copy (`test_mt -DMT_BENCH`, median of 7, µs)

| shape | nodes | walk, unique (move) | walk, kept (mark) | resend | tree copy | free of the copy |
|---|---|---|---|---|---|---|
| small record (+ string) | 2 | 0.0 | 0.0 | 0.03 | 0.0 | 0.0 |
| Dict 10^5 | 100,000 | 469 | 624 | 0.04 | 1,100 | 331 |
| list of 10^5 strings | 200,000 | 881 | 2,112 | 0.08 | 2,652 | 329 |
| raw Vector 64 MB | 1 | 0.5 | 0.5 | 0.04 | 6,842 | 176 |
| DAG of two Dicts | 100,029 | 484 (marks 99,986 shared inside) | 1.7 (29 left) | 0.05 | 2,457 (as a tree: 2x) | 767 |

The walk is cheaper than the copy on every shape; the copy also leaves the copy to free and doubles a DAG. No shape asks for
`Concurrent.copy` (T1-D8 (a)): not offered.

Ring (T1-D10): a 64 MB vector sent round 8 hops, each sender holding it during the send: with the exclusive rule 0.37 ms,
without 48.5 ms (8 copies). Decision 6 holds.

Remote free (T1-D11), 100 rounds × 10^5 cells of 48 B, freed by a second thread: remote 5.5 ns/cell, the owner's allocation with
drain 19.1 ns/cell, slabs 19 → 19. Adopt: 2.3 ns/cell, but slabs 19 → 463 (444 MB that the producer never gets back).

## For T1c-1

1. The allocator, not the counts, misses 8%: drop the owner test from the local free path. Test the owner only when a cell dies
   through the flagged path (it was shared, so it may be foreign), and give back cells of moved (local, foreign) messages by a
   per-crossing count or a periodic sweep of foreign slabs, so the producer/consumer drift (444 MB above) does not happen.
2. Keep `fmn_excl_reclaim` out of line; keep the flagged release inline.
3. The 8% worst then rests on the count tests in pure alloc/free loops (bintree +8.6%, list fold +7.4%, spectral +7%): accept
   MT mode at that cost for MT programs only (decision 3: two runtime modes), since ST programs keep the ST text.
4. Gaps the MT text must close before anything is shared: the 12 raw count writes of `fmn_rt.h`'s `fmn_vec_*` (`repeat`, `push`,
   `unique`, `set`, `append`); the "is it static" tests `rc >= FMN_IMMORTAL / 2` (`fmn_lazy.h`, `fmn_vdom_diff.h`, the
   `FMN_DROP_ALL` check), which take a shared object for a static; per thread live counts summed at the end; heap records that
   outlive their thread; lazy cells in the walk; globals made sticky after initialization (the generator).
5. TSan: not run here (libtsan is missing on this machine for gcc and the system clang); `FMN_RC_READ` is a relaxed atomic load
   under TSan so the plain-read fast path is not reported.
