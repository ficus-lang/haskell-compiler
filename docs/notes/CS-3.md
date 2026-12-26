# CS-3: memory and time of the C step (slices 3 and 4 of COMPILE-SPEED)

The C (`--output=x.c`), `.types` and `.mono` stay byte identical. Four changes:

1. **No `.types` text unless it is asked for.** `Type.Dump.render` takes a flag; a build to C needs its facts and its problem count only.
   `Firmiana.TypesFile` writes the text for `--output=x.types`, `x.mono`, and for a module that has problems.
2. **The generated C is packed function by function** (`Firmiana.Mono.CGen.Pieces`): exact UTF-8 strings (`String`, unpinned), not lists of
   lines, and not ByteStrings (their pinned buffers took 1.5 GB for the many small pieces). The 70 searches that choose the runtime files
   read a **digest**. New searches must be of the kinds named at the top of the module.
3. **Each pass is evaluated when it ends** (`Firmiana.Timings.pass` in `Make.hs`), and what a pass has for later (counters for
   `FIRMIANA_KNOWN_STATS`, the order of the managers, dumps) is taken there. Before, the typed trees of all modules and the programs between
   the passes were alive until the C was written, through values not yet evaluated. A new pass: use `Timings.pass`, and take
   its counters with `Timings.counts`; do not name an older program in a later line.
4. **An alias without parameters is read out once per module** (`Type.Readout.Shared`), not at every node that has it.

`FIRMIANA_ERASE_STATS`, `FIRMIANA_TWIN_STATS` and `FIRMIANA_SPLIT_STATS` now print before the lines of the later passes.

## Measurements

25 Dec 2026, kernel 7.3.11, the compiler's own source (582 modules to 99 MB of C), `FIRMIANA_TIMINGS=1`, medians of 2, serial.
Haskell: `+RTS -xn -A16m -M9g`; before is elmficINTEG32, because integ/dec35 runs out of heap (its passes differ a little).
Self-hosted: clang -O2; before is feat/dev1 354f9da70, both compile the same source.

| | wall | CPU | peak | front end | C generation |
|---|---|---|---|---|---|
| Haskell before | 122.6 s | 166.8 s | 6.6 GB | 10.2 s | 57.5 s |
| Haskell after | 83.8 s | 97.0 s | 2.3 GB | 6.0 s | 18.1 s |
| self-hosted before | 88.3 s | 87.0 s | 2.15 GB | 14.8 s | 13.8 s |
| self-hosted after | 77.4 s | 76.2 s | 0.91 GB | 8.5 s | 11.1 s |

The C step of fixedpoint, on the project of dec35 that ran out of heap at 9.2 GB (no FIRMIANA_TIMINGS): elmficINTEG32 8.7 GB, after change 1 and 2
4.4 GB, after 3 and 4 2.3 GB; the C is that of elmficDEV1 (run with a copying collector). FIRMIANA_TIMINGS=1 evaluated the passes before this change too,
so it lowered the peak of the old compiler; compare peaks without it.

What is left at the peak: the typed trees of all modules during specialization. Largest rows now: RC insertion (17 s, 23 s self-hosted; the
borrow inference is most of it) and C generation (18 s, 11 s).
