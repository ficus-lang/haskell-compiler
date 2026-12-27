# REV-3: review of the allocator (AL-1 to AL-3) with MT-F2, 27 December 2026

Branch `review/alloc` from perf/al3 69f447a6c, `bin/elmficAL3`. Nothing repaired. Programs: `firmiana-tests/alloc-review`.

## Verdict

**Sound: merge.** No fault in the bitmaps, looks, history, remote lists or MT-F2's queue. The findings are at the edges, and those with memory
errors are older than AL-1.

## Findings

**1. Medium, wasm32, older than AL-1: a string of almost 4 GB gets a cell of 16 bytes.** `fmn_alloc` computes the class as `(bytes + 7) >> 3`. With a
4 byte `size_t` the last 7 sizes wrap to 0, and `fmn_size` lets them through. Plain Firmiana code reaches it with 14 MB of memory: `src/Join32.fmn`
joins 4096 pieces of 1 MB. 34 or 40 bytes under 4 GB (both ends of the window) the join writes over live memory, and a later read or write
traps. 30 under: "out of memory", 60 under: a plain abort, both right. `wrap32.c` shows the class. Repair: `fmn_size` keeps 7 bytes more free.

**2. Low, latent, older than AL-1 (T1c-m): the remote list needs 8 byte pointers.** Its link is the cell's second word, which with 4 byte pointers is
the tag and the class. The owner then reads the class from a pointer (`link32.c` on wasm threads: class 0 for a cell of class 3). No target we
ship has threads and 4 byte pointers; `fmn_mt_work.h` has code for one. Repair: a static assertion, or the link at byte 8.

**3. Low: a full memory ends without a message.** The pool, `malloc`'d and huge blocks call `abort` alone; only `fmn_size` says "out of memory"
(`full.c`). On wasm32 with 256 MB the bitmap pool gives out 216 MB, the plain pool 248, mostly because each block of slabs takes 1 MB more for its alignment.

**4. Low, note: AL-3.md says that cells in the bitmaps "are used for other classes as before, when a page is empty".** They are not: a page keeps its class
to the end. A program that needs 24 MB of one class after another holds 766 MB after 31 classes (`shift.c`; plain pool 745). It does not
grow further: 12 million mixed allocations after that added nothing.

## Attacked without a finding

`rnd.c` runs random programs: trees, scattered lists, vectors past 2 MB, tokens, single frees, messages moved and shared. A shadow table, called at
every birth and death, sees overlaps, double frees and a page with two classes; at barriers an audit of every pool sees a free cell in two places and
a lost one. The small limits make nearly every walk mark, look or turn the history.

| attack | result |
|---|---|
| a cell in a bitmap and on a list; a page with two classes | none; pages never change class |
| frees by other threads, 1 to 16 threads | every cell goes home or into the audit |
| threads that end with objects, which the main thread drops, keeps and sends on | right |
| counter and history across threads | thread local; no report from ThreadSanitizer |
| realloc, `mremap`, blocks over 2 MB | contents hold |
| exit during drop walks (`src/ExitMid.fmn`) | code 7 at 1 to 16 workers |
| kills, sends and awaits with MT-F2's queue (`src/AllocMix.fmn`) | output equal to one thread without a pool |
| wasm32, ST and MT text on one thread | right |

Random runs: RUNS_LINE
Firmiana programs: 65 runs with `FMN_DROP_ALL`, `FMN_CHECK`, ASan, TSan, clang and default limits, 0 wrong.

Eight runtimes broken on purpose are all found (`run.py --mutants`). A ninth is not: `fmn_pool_look` without its owner test. A foreign cell on a class
list belongs to a thread that ended, so the mark races with nobody; `test_pool_look.c` covers it.

## What no test proves

- Memory order on ARM: all runs were on x86-64. ThreadSanitizer (gcc only; clang has no runtime here) checks the order it sees, not every order.
- `fmn_mt_pool_release_others` (reload of a native GUI program): read only. It is right if the main thread holds no object at that point.
- Windows and macOS; a real memory of 4 GB on wasm32.
- Peak memory with many workers: each worker keeps the most it ever used of each class, so the sum can reach the number of workers times one peak.
- Speed was not measured.

## Repeat when these files change

| file | run |
|---|---|
| `fmn_pool.h`, `fmn_mt_{slab,pool,bulk,hist,look,drop,free,alloc}.h`, the pool part of `fmn_rt.h` | `run.py --minutes 5` and `--mutants`, `runtime/test.sh` |
| `fmn_mt_cross.h`, `fmn_mt_shared.h`, `fmn_mt_stop.h` | `progs.py --elm BIN --elm-home H`, steps `mtf1`, `mtf2` |
| `fmn_size`, `fmn_alloc`, `FMN_VECTOR_BYTES` | `wrap32.c`, `Join32.fmn` with 30, 34, 40 and 60 |

ST and MT have the same text twice (pages, marks, looks): a repair of one needs the other.
