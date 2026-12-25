# CS-3: memory and time of the C step (slices 3 and 4 of COMPILE-SPEED)

The C (`--output=x.c`), `.types` and `.mono` stay byte identical. Four changes:

1. **No `.types` text unless it is asked for.** `Type.Dump.render` takes a flag; a build to C needs its facts and its problem count only.
   `Ficus.TypesFile` writes the text for `--output=x.types`, `x.mono`, and for a module that has problems.
2. **The generated C is packed function by function** (`Ficus.Mono.CGen.Pieces`): exact UTF-8 strings (`String`, unpinned), not lists of
   lines, and not ByteStrings (their pinned buffers took 1.5 GB for the many small pieces). The 70 searches that choose the runtime files
   read a **digest**. New searches must be of the kinds named at the top of the module.
3. **Each pass is evaluated when it ends** (`Ficus.Timings.pass` in `Make.hs`), and what a pass has for later (counters for
   `FICUS_KNOWN_STATS`, the order of the managers, dumps) is taken there. Before, the typed trees of all modules and the programs between
   the passes were alive until the C was written, through values not yet evaluated. A new pass: use `Timings.pass`, and take
   its counters with `Timings.counts`; do not name an older program in a later line.
4. **An alias without parameters is read out once per module** (`Type.Readout.Shared`), not at every node that has it.

`FICUS_ERASE_STATS`, `FICUS_TWIN_STATS` and `FICUS_SPLIT_STATS` now print before the lines of the later passes.

## Measurements

