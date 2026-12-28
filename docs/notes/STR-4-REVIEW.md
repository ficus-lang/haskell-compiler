# REV-4: soundness review of STR-4 (all four slices), 27 December 2026

Branch `review/str4` from perf/str4d `0cd9fe099` (the C of `bin/elmficSTR4d`, a9412c4d7: the later commit has only two expected files). Nothing
repaired, no compiler built. Programs: `firmiana-tests/str4-review`.

## Verdict

**Sound: merge, together with ALLOC-FIX** (finding 1; both are meant for INTEG-39). No program got a wrong text, a use after free, a double free,
a leak or a data race through `++`, `String.concat` or `String.join`.

Why it holds, in one paragraph. The runtime changes a text only when its count is 1 (2 with this thread's position cache, which lets go first).
That is safe when no holder is without a count. The compiler's three new rules (`growCall`, `LeafSplit`, `BorrowGrow`) only choose a kernel or
propose an owner; the counts come from the walk that was there before, by the letters `ob`, `bo`, `oo`. In that walk a variable that a borrowed
argument reads is live at the owned argument, so the owned one gets a count of its own (`callArgs`): the consumed operand of `f s (s ++ x)`,
`s ++ f s` or `String.join s [ s, x ]` has count 2 and is copied. I found no path around it, by reading and by the tests below.

## Findings

**1. Low, wasm32; the fault is REV-3's finding 1, STR-4 brings it nearer.** `a ++ b` that consumes `a` asks for room for `a` once more:
2 × len a + len b + 37 bytes, where a copy asks for len a + len b. In the last 7 sizes below 4 GB `fmn_alloc` wraps to a cell of 16 bytes
and the text is written over the heap. Two texts of 1.43 GB reach it, and they fit a memory of 4 GB; before STR-4 it took a text of 4 GB.
`rt/limit32.c` under wasmtime: at 4294967252, …55 and …58 the program traps in `fmn_sg_append` (out of bounds memory access); one byte
below and above it stops as it should. With the runtime of fix/alloc1 (`fmn_size` keeps 7 bytes free) every size stops with "out of memory", and
`test_strgrow` and `test_strgrow_mt` pass on that runtime (gcc, ASan + UBSan, FMN_DROP_ALL + FMN_CHECK, ThreadSanitizer). Repair: none in STR-4;
do not merge it without ALLOC-FIX.

**2. Low, test builds, leaks only: the object check of FMN_DROP_ALL calls a view of a text with room bad.** `fmn_check_object` (fmn_rt.h) still
demands `p->data == p->bytes` of a view's parent. STR-4 changed the line for the text itself (`fmn_check_room`), not the one for its view. The
check only sees objects that are live at the end, so a sound program never meets it; a leaked view is then reported twice, once wrongly
("is no suffix of a string that owns its text"). `rt/dropview.c`. Repair: `(p->data != p->bytes && !fmn_check_room(p))`.

**3. Low, the note: a kept text can hold four times its length, not twice.** STR-4.md says twice. A view that takes over its parent's block
keeps the block while it is a quarter of it or more (`fmn_sg_open`), and nothing gives the rest back until the text is copied. By reading; no
program. Repair: the sentence.

**4. Low, work, for the list "still quadratic" of STR-4.md: an alias on the tuple.** `step x (( s, k ) as p) = ( s ++ x, k + 1 )` (with `p` used
in another arm, `stepWhole` in `src/Attack.fmn`) leaves `s` lent by `p`: the C is `fmn_str_append_r(s, x)` and then a drop of `p`'s text, so `s` is written
in front of `x` at every step. Right, and quadratic in a fold.

## Attacked without a finding

The numbers are those of the review list in STR-4.md.

| attack | program | result |
|---|---|---|
| 1. a holder without a count: `f s (s ++ x)`, a variable captured by a closure, by a partial application, by a closure that is called twice and by a kernel's function argument (`String.foldl`, `foldr`, `map`, `filter` over the text they change) | `Attack.holder`, `shorts` | the consumed operand has count 2: copied; the old text is printed unchanged |
| the position cache: a text in the cache is appended to, cut by a view, sent to another thread | `Attack.views` (`index`), `Threads` | the cache lets go before the text changes; a cached text that crossed is copied |
| 2. the order: `s ++ f s`, `f s ++ s`, `String.join s [ s, x ]`, a read by `let` before the append, lists that are fused, nested record updates | `Attack.order`, `App.passes` | the count is taken before `f s` runs |
| 3. `dies`: two fields of one record in one `++`, a field twice, a pattern variable lent by a cell, the same cell matched twice, a cell that `swap` reuses | `Attack.fields`, `cells` | right |
| 4. views: a text and its view in one `++` (either side, with and without a second owner), two views of one text in a `join` with a third as the separator, a queue, a stack, `uncons` and append | `Attack.views` | right; the parent is cut only when the view is its one holder |
| 5. `join` takes a string out of the list: a shared tail behind it and before it, the string twice, as the separator, behind the eighth cell, a list used again | `Attack.joins` | right; a cell with two owners stops the search |
| 6. strings in a Dict, Array, Set, Maybe; a model that grows over 3,000 updates and keeps old texts | `Attack.boxes`, `App` | right |
| 7. threads: a text that 18 processes hold, texts moved in messages with their room, as views, in lists, over 2 MB, out of the sender's cache; a short text the receiver owns; a list that dies in `join` | `Threads`, `threads.sh` | 84 runs, 0 to 16 workers, 6 builds: the output of one thread without STR-4; no report from ThreadSanitizer, ASan or FMN_CHECK |
| 9. top level strings and lists, lifted constants, `++` on lists | `Attack.tops` | a global is never consumed: 0 calls in the C give a literal or a global to a consuming operand |
| 10. structs taken apart: an arm that returns the tuple whole, one that uses no part, `as p`, one text in both parts, two parts in one `++`, a struct in a struct, a tuple in a tuple | `Attack.parts` | right, no part dropped twice or lost |
| 11. a step function that is passed, partly applied, composed, kept in a list and called directly | `Attack.values` | right |
| 12. both ends, slides, the quarter rule, texts from 50 KB to 4 MB, by append and by prepend (realloc, then a mapping of its own above 2 MB) | `Attack.large` | right |
| sizes near 4 GB on wasm32 | `rt/limit32.c` | finding 1; right with ALLOC-FIX |
| 8. C functions that keep `data` | read only | a sync extern has the pointer for the call, an async one copies; the ports API hands a sealed string over |

- **By hand:** `run.py`: `Attack.fmn` and `App.fmn` equal Elm 0.19.3 with gcc -O2, clang -O2, ASan + UBSan without the pool, FMN_DROP_ALL, TinyC and
  WASM; with each of the three switches and `--no-rc`; on the MT runtime (clang, ASan). 38 checks, 0 failures.
- **Random:** `fuzz.py`, 400 modules of step functions, loops and folds over Strings, tuples, triples, records and lists, each function called with
  values that nothing else holds, with values printed again afterwards, with one value in two arguments and with a text and its view. Against
  Elm 0.19.3 and the C with `FIRMIANA_NO_STRGROW=1`: TinyC with the pool, ASan + UBSan, FMN_DROP_ALL; every fourth seed also `_PARAMS=1`, `_PARTS=1`,
  clang -O2 and WASM. **392 pass, 0 fail**, 8 skipped (node gives up on the reference); 28,349 consuming calls in the C of those that passed.
  No program was refused by the compiler.

**Planted faults.** 24 faults in the C with STR-4 (`fuzz.FAULTS`): 19 in the runtime (the owner test, the cache, the parent of a view, the cell's
left over bytes, slide, room, units, drops, overlap, five in `join`) and 5 in the calls the compiler wrote (a borrowed operand consumed, left
and right; a consumed one borrowed; a `join` that consumes a list it was lent; a count not taken).

| tests | found |
|---|---|
| `run.py --fault all` (the two programs by hand) | 24 of 24 |
| `faults.sh` (random programs, seeds 1 to 16; the six it missed again on seeds 17 to 64) | 18 of 24, then 3 more: **21 of 24** |
| `threads.sh … FAULT` (owner, a short text in a cell that crossed, cache, parent of a view, two of `join`, left over bytes), 20 runs each | 7 of 7, each by 20 of 20 runs |

**The random programs do not reach three paths**: no seed of 64 found the cache that keeps its count, the parent of a view taken with a second
owner, or the copy of an overlap in the wrong direction. Three more were found by 1 to 3 seeds of 48 only (the room test, a list cell with two
owners in `join`, a count not taken). For those six the 392 random programs prove little; the programs by hand find each of them.

The first version of `Threads.fmn` found two of its seven (owner, parent of a view): it lent the texts of a message where it meant to own them,
and its stale cache was right by luck. It now walks those paths. The first version of `Attack.fmn` missed three: the cell's bytes used without the owner test (it had no short text with two owners), overlap
with a second owner (no text with room for its view), and a slide that leaves the NUL behind. I added programs for the first two. The third
is no fault my programs can see (below).

## What no test proves

- **The NUL after a text.** Nothing in a Firmiana program reads it; C functions and file names do. `test_strgrow.c` checks it after each of
  20,000 random operations; I read the six places that write it.
- **C functions and hosts** that keep a pointer into a text (attack 8): read only. It was forbidden before; it fails sooner now.
- **The merge.** Only the runtime was put together with ALLOC-FIX (finding 1). The compiler with AL-3, CLO-FIX and the rest, and its own source,
  are the business of INTEG-39 and of job `str4d`.
- **The faults of the pass** (`FIRMIANA_RC_MUTATE=bN`, `eN`) were not run again: step `rccheck`. RcCheck cannot be switched off, so a wrong
  count is planted in the C here, not in the pass.
- The random programs have no custom types, Dict, Array or processes (those are by hand), and no text over 6,000 characters.
- ThreadSanitizer ran with gcc only. x86-64 Linux only: no ARM, Windows, macOS, browser.
- Speed and the growth limits (step `strgrow`) were not measured again.

## Repeat when these files change

| file | run |
|---|---|
| `fmn_strgrow*.h`, the String part of `fmn_rt.h`, `fmn_strview.h`, the cache in `fmn_ustring.h` | `run.py`, `run.py --fault all`, `rt/run.sh W fix/alloc1`, `threads.sh`, `runtime/test.sh` |
| `Rc/StrGrow.hs`, `BorrowGrow.hs`, `LeafSplit.hs`, `Rc/Walk.hs`, `Borrow*.hs` | `fuzz.py --seeds 1-400` (15 minutes), `run.py`, steps `strgrow` and `rccheck` |
| `fmn_mt_cross.h`, `fmn_mt_ustring.h` | `threads.sh`, and with `owner` and `crossed` as the fault |

All of them inside one scope: `systemd-run --user --scope -p MemoryMax=10G -p MemorySwapMax=0 -- timeout N …` (`rt/run.sh` uses 3 GB). The
`--no-rc` build of `Attack.fmn` frees nothing and peaks at 2.5 GB (90 MB with counts): keep the texts of `large` small.
