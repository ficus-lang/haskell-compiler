# PT-1 review (PT1-REV)

Reviewed: `perf/pt1` 407fd743 (`elmficPT1`): `StrideGuardCheck`, `StrideGuard`, `CGen/StrideGuard` and the diff against c7768bc0.
Branch `review/pt1`. No compiler code changed, no new binary.

**Verdict: merge.** No read or write outside a vector was found. The decision on the compiler's own C (+2.27%) stays open; finding 1 adds
a number to it.

## 1. Tried

Each program ran with the pass and with `FIRMIANA_NO_STRIDEGUARD=1` under gcc ASan + UBSan without the pool, and with `-DFMN_CHECK`
(`firmiana-tests/strideguard/review/rev.py`): equal output.

1. **A vector that gets shorter or is replaced** (`RevLength`, `RevMixed`, `RevExits`): a helper that slices on one path, two vector
   parameters that change places, one replaced by the other, a sliced alias, a `case` with a short branch, the loop called from
   its own turn, one vector as two parameters, a swap with one index out of range. Refused, or only the tests of the vector that keeps its length go. `Reenter.comesBack` protects the stack depth only: a call that
   comes back enters the function at its condition.
2. **Helper copies** (`RevHelpers`, `RevNames`, `RevExits`): a helper called with an index in range and with one from the data, helpers
   five deep, one that calls itself, two that call each other, names bound again by `let`, patterns, a record and a
   lambda, reads and helper calls in the exit branch (tests kept, the origin called), local loops with captured vectors. All 649
   faults (`FIRMIANA_RC_MUTATE=tN`) of four of the programs are rejected.
3. **The condition** (`RevCond`, 40 calls): scale 64 with the ends 2^56 and 2^56 + 1, offsets 2^61 and 2^61 + 1, the literals -7 and
   2^62 - 1 beside a parameter, a factor and sums that wrap, down from 2^56, steps 2^62, 2^62 + 1, 2^63 - 1. 13 calls take the fast
   loop: those worked out by hand.
4. **Threads** (`review/M1Threads.fmn`): `mt.fmn`, with workers and parent cutting and writing the shared vector as its last users.
   0 and 4 workers, `-O2`, ThreadSanitizer, ASan + `FMN_CHECK`: one output.
5. **Builds**: tcc, clang, gcc `-O3`, `--no-rc`, wasm32 (with the guards), `FIRMIANA_HOIST_DISPATCH=1`, `FIRMIANA_NO_HOIST=1`: equal output.

Read: the C generator gets the program that `RcCheck` passed, unchanged, and `RcCheck` always runs in a counted build; F and the loop
stand in one C function, F leaves by `return` or `continue` only; every term that could overflow stands behind the terms that bound
it.

## 2. Found

1. **Compile time: +3.4% and +4.6% user instructions** on the compiler's own sources (PT-1's copy: 489 modules, 2 claims, 82
   refusals). Pass off 1169.95 and 1170.28 G, on 1223.4 and 1209.7 G: about 4 s of 120; peak memory equal. A profile has no samples
   in `StrideGuard`, `StrideGuardCheck` or `Reenter`; the increase lies in the collector and in string comparison. Probable cause,
   not shown: with one claim `RcCheck` runs `HoistCheck.hoistCheck` over the whole program once more, and `captures` of all clones is
   computed four more times. Not fixed: it belongs to the size decision.
2. **Worst case** (`review/slowgen.py`): a loop with 40 calls of helpers three deep, eight calls each: +62% instructions (0.10 s),
   then refused for its size. Linear in the calls.
3. **Older than PT-1:** `mt.fmn` with `-DFMN_DROP_ALL` and 4 workers stops with "free of an object that is not live", also built by
   `elmficINTEG27b`; clean with 0 workers and under ASan without the pool. Not looked into.

## 3. Added

Six cases in the gate step `strideguard` (`cases/Rev*.fmn`; faults for `RevHelpers` only), expected line raised. The step through
`gates.sh` on `elmficPT1`: 17 programs, 0 failed, 115 fast loops taken 1613 times, 250 faults rejected; 6.5 minutes (before: 4.6).
