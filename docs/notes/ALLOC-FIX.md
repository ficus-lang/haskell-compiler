# ALLOC-FIX: the findings of REV-3 repaired, 27 December 2026

Branch `fix/alloc1` from review/alloc 55eae3681, for INTEG-39. Runtime only. The findings are in `ALLOC-REVIEW.md`.

## 1. Sizes that wrap (only where `size_t` has 4 bytes: wasm32)

`fmn_size` now refuses a size above `SIZE_MAX - 7`, so rounding up to 8 bytes cannot wrap. All the places looked at:

| place | result |
|---|---|
| `fmn_alloc` (ST, MT, page builds), `fmn_reuse` | right: every size that can be so large comes from `fmn_size` |
| `FMN_VECTOR_BYTES` in new, regrow, FFI, ports, the MT copy | right: the callers stop at half of `SIZE_MAX` or less |
| `fmn_huge_len` | 64 bit systems only, and it has a limit |
| `String.split`, `lines` (8 bytes for each byte), `indexes` (16), `words` (4 for each word), `Url.percentEncode` (3) | **wrapped**: from 512 MB of text for split and lines, 256 MB for indexes. The program then wrote after a small buffer. Now through `fmn_size` |
| tables of the regex compiler | now through `fmn_size` |
| buffers that double: file, stdin, flags file, the runner's input | **wrapped** at 2 GB. Now they end as a failed `realloc` does; so does a file of 4 GB or more |

These were older than AL-1, as finding 1 was.

## 2. Threads need 8 byte pointers

A static assertion in `fmn_mt_pool.h`. wasm32 without threads may still have the MT text (`FIRMIANA_MT=1`): there no cell is remote.

## 3. A full memory says so

`fmn_oom` (`fmn_rt.h`) flushes stdout, prints `Firmiana: out of memory` and ends with exit code 1 (since STOP-1; before, `abort`). It is called for slabs, `malloc`'d and huge blocks, `realloc` and
`mremap` of vectors, the stacks of the drop, the crossing and the copy, and a vector whose size does not fit. It is out of line and only follows a system
call. Instructions, old and new runtime:

| program | gcc | clang |
|---|--:|--:|
| binary-trees 18, no workers | 3 872 008 067 to 3 872 020 469 | 4 504 399 150 to 4 504 396 756 |
| binary-trees 18, 1 worker | 3 898 059 991 to 3 898 076 854 | 4 575 164 917 to 4 575 162 118 |
| nql, 2 repetitions | 7 813 684 172 to 7 813 684 630 | 7 957 740 564 to 7 957 739 625 |

Not changed: scratch buffers elsewhere (sort, JSON, scheduler, virtual DOM and others) still abort without a message when `malloc` gives nothing.

## The gate step `allocsize`

`firmiana-tests/alloc-review/gate.py`, some 5 seconds, at most 300 MB for a run: `oom.c` (12 ways to a full memory in 8 builds), `wrap32.c` (the sizes from
33 to 41 bytes under 4 GB), `link32.c` (must not compile with threads on wasm32), `Join32.fmn` with 30, 34, 40 and 60. With the runtime before the repair
104 of its 110 checks fail.

## For INTEG-39

STR-4's `fmn_strgrow.h` takes its sizes from `fmn_size`, so they are safe, but `fmn_sg_extend` calls `abort` after a failed `realloc`: use `fmn_oom` there.
