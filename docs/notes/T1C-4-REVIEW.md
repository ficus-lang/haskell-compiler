# T1c-4 review: soundness of the posted calls, the GUI workers and the restart

12 Dec 2026. Reviewed: `feat/t1c4` at 57166011 (binary `bin/elmficMT7`), the diff
`2e86ee46..57166011 -- runtime compiler/src/Firmiana/Mono terminal/src`, `docs/notes/T1C-4.md`, `docs/notes/T1C-3.md` sections 5 to 7,
`docs/notes/T1C-3-REVIEW.md` section 7. Branch `review/t1c4` (worktree `ficcus-haskell-compiler-t1c4r`). No runtime or compiler file
is changed; the review adds `firmiana-tests/t1c4r/` and this note.

Not reported, known already: the kill check of `fmn_mt_call_later` happens when the proxy is queued, not at the call (being fixed on
`fix/t1c4-kill`).

**Verdict.** The posted call is sound: ownership of the closure, the result and the error, kill and `Cli.exit` at every point of a
call, and the classing of extern tasks all held under ThreadSanitizer, ASan and delays. The GUI hold and the restart held too, with
one condition: **a worker `.gui` that includes `fmn_io.h` does not compile today** (M1), so everything in a GUI beyond the gate's
own program (no flags, no Console) was tested with that one line corrected in the generated C. Two should-fix items, one of them
older than T1c-4 but reached through the restart.

| | Finding | Status | Case |
|---|---|---|---|
| M1 | A native `.gui` with workers whose program takes flags, or uses Console, does not compile: `fmn_rx_reset` assigns to `fmn_io_code`, a macro in an MT program | reproduced (C compiler error, every build) | GrIo, GrFlags |
| S1 | A token of an asynchronous extern task survives `fmn_rx_stop`: the new run's first token has the same number, and the old thread's completion resumes the new run's process with the old value | reproduced (every run, `FMN_WORKERS` 0 and 4) | GrToken, GrToken2 |
| S2 | A worker whose stack of `FMN_STACK_MB` cannot be had gets the default stack without a word: under an address space limit (32 bit) the later workers have 8 MB and a deep recursion dies there | reproduced (SIGSEGV, 3 of 3 runs under a 3 GB limit) | checks.py `stack` (X4Stack) |

## 1. How the cases run

```
python3 firmiana-tests/t1c4r/run.py --elm bin/elmficMT7 --elm-home H [--runs 10] [--only a,b] [--fixed] [--no-tsan] [--no-asan]
python3 firmiana-tests/t1c4r/gui.py --elm bin/elmficMT7 --elm-home H [--runs 3] [--only a,b] [--fixed]
```

`run.py` is the loop of `firmiana-tests/t1c3r/run.py` (O2, ThreadSanitizer, ASan+UBSan, each also with random delays at the anchors;
clean = ends in time, exit code and stdout of the `FMN_WORKERS=0` run, `live 0`, no report) with the shims of
`firmiana-tests/t1c4/shim.c`, which are deliberately not thread safe and count calls that overlap or run off the loop thread. It adds
three delay points in T1c-4's own text: the entry of `fmn_mt_call_task` on the worker, between the proxy table and the queue in
`fmn_mt_proxy_start`, and before a cancel is looked up on the loop thread. `checks.py` (run after the loop; `--only stack,class`)
holds what one compile or one run under a limit shows.

`gui.py` builds `gui/src/GrApp.fmn` and `GrIo.fmn` as `firmiana-tests/hostrx/mt_cases.py` does (hostrx's `driver.c` as the stub
host, real clock) in three flavours: `asan` (ASan+UBSan, `FMN_STATS`), `rel` (ASan+UBSan without `FMN_STATS`: the teardown of a
released program, whose top-level constants stay) and `tsan`. The pool is on in all three, so a use of a freed worker slab is an
ASan report. Because of M1 the GrApp cases are compiled through a `cc` wrapper that corrects the one line in `index.mjs.rx.c`
(`T1C4R_FIX_IO`); GrIo and GrFlags are the same sources without the wrapper.

A finding case says `REPRODUCED` on 57166011 and must be clean with `--fixed`. Every build and run is under
`systemd-run --user --scope -p MemoryMax=10G -p MemorySwapMax=0`.

## 2. Must fix

### M1. A worker `.gui` with `fmn_io.h` does not compile (items 2 and 3)

`runtime/fmn_host_rx.c:700`, in `fmn_rx_reset`:

```c
#ifdef FMN_IO_H
  fmn_io_code = -1;
#endif
```

In an MT program `runtime/fmn_io.h:27-28` has `static int fmn_io_code_at = -1;` and
`#define fmn_io_code __atomic_load_n(&fmn_io_code_at, __ATOMIC_ACQUIRE)` (T1c-3 M2), so the line is not an assignment:

```
index.mjs.rx.c:1877:15: error: lvalue required as left operand of assignment
-- NATIVE GUI COMPILE FAILED --
```

Which programs: every native `.gui` that reaches `Concurrent.spawn` (so `FMN_MT`) and whose unit includes `fmn_io.h`. Seen with a
program that imports Console (GrIo) and with one that only takes flags other than `()` (GrFlags: `Program Int Model Msg`; the
flags code includes the header). So a worker GUI with a real flags record does not build at all. `firmiana-tests/hostrx/mt`'s GwApp
has neither, which is why the gate did not see it.

Fix: reset `fmn_io_code_at` in an MT program (best as a `fmn_io_reset()` next to the two definitions in `fmn_io.h`, so the reactor
does not name the variable), and give the hostrx MT program flags and a `Console.print` from a domain.

Behind the line nothing else was found: with it corrected, GrIoPatched (two domains print from their workers, a stop, a second
run) and every GrApp case below are clean. `Cli.exit` cannot be reached in a `.gui`: the compiler refuses it in a page.

## 3. Should fix

### S1. A token of an asynchronous extern task survives the restart (item 3; older than T1c-4)

`fmn_ffia_teardown` (`runtime/fmn_ffi_async.h:197`) cancels the live tokens, frees the table and drains the posts; a new slot
starts at generation 1 (`:95`). The order of events (GrToken, `FMN_WORKERS` 0 and 4 alike):

1. Run 1: `slow 150 11` starts; its token is slot 1, generation 1. The shim's thread sleeps 150 ms. The shim has no cancel
   function, which the contract allows ("a first completion after a cancel is legal and ignored").
2. After 20 ms the host calls `fmn_rx_stop`: the token is cancelled, the table freed.
3. `fmn_rx_start`, run 2: `slow 700 22` starts; the new table's first token is slot 1, generation 1: the same number.
4. The old thread wakes and calls `fmn_ffi_succeed_int(token, 11)`. `fmn_ffia_apply` finds a live slot of that generation and
   resumes run 2's process: the app says `slow 11`, never `slow 22`. The real completion, 550 ms later, then meets a released
   slot of its generation: the exit of GrToken2 below (GrToken stops before that).

GrToken2 is the other order: run 2's token has been completed when the old completion arrives. The slot's last generation
matches, so the debug check takes it for a second completion: `the asynchronous extern task gr_slow was completed twice (the
second time by fmn_ffi_succeed_int)` and `exit(1)`, which in a `.gui` ends the host process (3 of 3 runs). If the two tasks had results of different classes it would be
`fmn_ffia_die`. No memory is touched wrongly (the value is built from the message by class), but a reload can hand the new page
an answer of the old one or end the process.

The host cannot help here: `fmn_host.h` (Restart) makes the host drop its own tokens, but these belong to the user's threads.
Fix: let the generation go on over a teardown (one static counter that the first generation of a new table starts from, or an
epoch in the upper bits), so a token of an earlier run never matches.

### S2. The fallback of a worker's stack is silent and uneven (item 5)

`fmn_mt_thread_start` (`runtime/fmn_mt_work.h:245`) asks for `FMN_STACK_MB` (1024) and, if `pthread_create` fails, creates the
thread with the system's default stack. The order of events (X4Stack: six domains, each a recursion of 3,000,000 frames;
`prlimit --as=3221225472`, the address space of a 32 bit Linux process; `FMN_WORKERS=4`):

1. `fmn_run_main` gives the program thread 1 GB; the first spawn starts the workers.
2. Worker 1 gets 1 GB. For worker 2 the mapping fails; it is created with 8 MB. Workers 3 and 4 likewise. Nothing is said.
3. The domains are placed round robin. Those on worker 1 finish; the first one on worker 2 overflows its stack: SIGSEGV, no
   message (3 of 3 runs). With `FMN_WORKERS=0` and `=1` under the same limit, and with 4 workers without a limit, the result is right.

So the same program works or dies by the worker a domain lands on. On a 32 bit target this is the default state: the program
thread and two workers already ask for the whole address space, and the heap needs room too (a slab that cannot be had is
`abort()`). On 64 bit it needs `ulimit -v` or strict overcommit (`vm.overcommit_memory=2`, where every 1 GB stack counts against
the commit limit; argued, not run). musl's default thread stack is 128 KB, where the fallback is much worse than glibc's 8 MB.

A cgroup memory limit is not a problem: only touched pages count (all cases here ran with 8 workers under `MemoryMax=10G`). What
a deep recursion touched stays resident until the worker ends: X4Stack peaks at 108 MB with one thread and 425 MB with 4 workers.

Fix, in order of value: (1) one size for all workers: on failure halve the size (down to a floor such as 64 MB, then the default)
and use the size that worked for the rest; (2) on a 32 bit target a smaller default for workers (`sizeof(void *) == 4`); (3) one
line on stderr when the size asked for was not had (`FMN_STATS`, or always when `FMN_STACK_MB` was set by the user). Note that in a
`.gui` the program thread is the host's UI thread with the host's stack, while its domains have 1 GB: the reverse unevenness, by
design.

## 4. What held (argued, and stressed without a failure)

**Item 1, the ownership of a posted call.**
- The binding of kind `FMN_MT_BIND_CALL` is known to the step that made it only; `fmn_mt_call_root` empties it before the drop, so
  the closure's count passes on once. A closure with one holder moves (its Strings with it), a shared one is marked, a sticky global
  task (`unit`, `here`) is not walked. The result and the error cross back as every message of T1c-3.
- Kill: before the proxy starts (the proxy is dropped, the C is not called), during the call (the C finishes, the result is dropped
  on arrival), after the result is on its way (the RESUME finds the process dead and drops the value). The proxy table holds the
  caller's count and the RESUME carries it home. A CANCEL is looked up by key; items of one thread stay in order (also through
  `fmn_mt_rx_hold`), so a reused address cannot be cancelled by an old item. A call is put behind the queue at most once.
- `Cli.exit` on a worker with calls waiting, running and returning: the loop condition stops further calls, `fmn_mt_posts_drop`
  drops CALL items with their counts and keeps the tail pointer of the kept (foreign) posts right, `fmn_conc_ending` is reset.
- Cases: X1Storm (6 domains x 30 rounds of two Elm processes that call with a moved and a shared String and are killed 0 to 2 ms
  later; 2 domains killed by `Concurrent.kill`; overlap and off-thread counters 0, sums fixed, `live 0`), X2ExitStorm (exit 7
  from a worker in the middle of the same traffic), both in all three flavours with delays at the three new points.

**Item 2, the GUI.**
- `fmn_mt_rx_hold` keeps the order: once one item waits, every later one waits behind it; two items of one worker (a CALL and its
  CANCEL, a send and a kill) cannot swap. A completion of the user's own thread in the same drain may pass a held item; no order
  is defined between the two.
- No lost wake-up: every call that runs the program ends in `fmn_rx_done_at`, which answers -3 while items are held (-4 first
  when parked; the answer to the park then says -3). `fmn_rx_continue` runs a slice of the queued work while there is some and
  the held items when it has ended; their steps run within that call's budget. The wake byte is one per non-empty period and both
  drains read the pipe under the lock; the pipe lives on over a restart.
- Starvation only where Elm has it too: held items wait as long as the sliced work goes on.
- A stop inside a call is refused; between slices, during a park and with items held it joins the workers first, then drops the
  held items (`fmn_mt_rx_drop`), the inboxes, the posts and the proxies with their counts. A start that failed on its flags has
  started no worker: its stop only resets, `fmn_mt_pool_release_others` finds no other heap.
- `fmn_rx_holds` is read only under `FMN_TIME`, where there are no workers.
- Cases: GrKill (six talking domains killed 1 ms apart while their sends and calls wait; also with every call cut to one step,
  `FMN_WASM_YIELD_STEPS=1`, so items are held all the time), GrRestart, GrIoPatched.

**Item 3, the stop and the restart.**
- After the join one thread is left. What the program thread dropped of the workers' objects sits in its own class lists;
  `fmn_mt_pool_release_others` takes those cells out before it frees the other heaps (GrRestart `asan`: a global Lazy value forced
  by a worker is dropped by the teardown, the next run allocates from the same lists; no report).
- A released build keeps the old run's globals (one set per restart, documented). They can point into a freed worker slab (the
  Lazy value below `words`), but the new run makes its own and never reads the old (GrRestart `rel`).
- The string index cache of the program thread is released by the teardown in every counted build; a String of a worker that the
  app sliced leaves nothing behind.
- Posts of the user's own threads: the queue and the pipe are not tied to a run; a post made before the stop runs in the next run
  (N5). Tokens: S1.
- `fmn_mt_started`, the round robin, the busy and left counts, the stop flag, `fmn_mt_gstuck` and `fmn_mt_cancels` are reset.
- Case: GrRestart: six stops 10 to 150 ms into the traffic of four domains (worker-forced global Lazy value, Strings of workers
  sliced by the app, calls of the user's C with Strings, a posting thread of the user's own that lives over the stops), a failed
  start between two runs, then a run that reads the off-thread counter (0).

**Item 4, the loop thread and a worker waiting for each other.** A posted call parks the process, never the worker's thread. A
thread waits only for a Lazy cell (its forcer is inside a step and ends it) and in the join. A force never spans a step, the post
queue has no limit and the pipe does not block. X3LazyCall: the loop thread sits in the user's C until a worker has passed a mark;
meanwhile the workers force two global Lazy values that need each other in turn, log through stdout and post calls behind the one
that runs.

**Item 6, the classing.** `Firmiana.Mono.MtCall.runtimeTasks` reads the C symbols from the overlay's own sources (Cli, Clock, Console,
FileSystem), so a new runtime task is classed by being declared there. The generated C of X5Class has `FMN_MT_ON_LOOP` in the
entries of the user's three tasks and in none of the runtime's five. A user's extern cannot take a runtime symbol: the prefix
`fmn_` is refused. Asynchronous tasks start on the loop thread as any posted binding. A package's extern tasks are not in the set,
so they are the user's: the loop thread, the safe side.

## 5. Results

57166011, `bin/elmficMT7`, 12 Dec 2026.

| Suite | Runs | Result |
|---|---|---|
| `run.py --runs 9`: X1Storm, X2ExitStorm, X3LazyCall, X5Class; o2, tsan, asan; with and without delays | 240 | 48 lines ok, 0 failed |
| `checks.py` `stack` | 7 | 4 ok; S2 reproduced (3 of 3) |
| `checks.py` `class` | 3 compiles | 3 ok |
| `gui.py --runs 3`: GrRestart (rel, asan, tsan; N = 1, 4), GrKill (asan, tsan; N = 0, 1, 4; whole and 1-step slices), GrIoPatched (asan, tsan; N = 0, 2) | 66 | 22 lines ok, 0 failed |
| `gui.py` findings: GrIo, GrFlags (M1, the build), GrToken, GrToken2 (S1; asan, N = 0, 4) | 12 | 4 reproduced |

## 6. Notes (argued only)

- **N1. The Lazy thread numbers run out over restarts.** `fmn_mt_lazy_threads` (`runtime/fmn_mt_lazy.h:17`) is never reset and a
  new worker takes a new number at its first force of a shared cell. `FMN_MT_LAZY_MAXT` is 264: after about 263 / workers restarts
  (66 with 4 workers) the new threads are not written down, and a cycle of forces over two threads parks for ever again
  (T1c-3 S2) instead of crashing with its message. Use the thread's index (`fmn_mt_self + 1`) as the number.
- **N2. `fmn_rx_ignored` does not know the held items.** A call with an unknown id (`runtime/fmn_host_rx.c:546`) answers
  `fmn_wasm_next()`: when the queued work has ended and items are still held, that is a delay or -1, not -3. gui-host keeps its
  continuation armed after a -3 whatever comes next, so it is not affected; a host that goes by the last result would leave the
  items until its next call. Same check as in `fmn_rx_done_at`.
- **N3. The backlog has no limit.** While a park or a long sliced computation lasts, the workers' items pile up in the post queue
  and the held list, and one `fmn_rx_ready(0)` or `fmn_rx_continue` delivers all of them (the deliveries are not counted against
  the slice, the steps are).
- **N4. A stop waits for a worker's step, however long** (documented). A domain in a long pure step, or in a FileSystem read of a
  FIFO, freezes the host's UI thread in `fmn_rx_stop`. The host's notes should say so.
- **N5. A post of the user's own thread is not tied to a run.** `fmn_post(f, env)` made before `fmn_rx_stop` runs `f` in the
  next run (or in the teardown's drain when the program has asynchronous extern tasks). The user's C must be ready for that;
  `fmn_host.h` (Restart) or FFI-DESIGN should say it.
- **N6. `Cli.exit` on a worker waits for the loop thread's C** (documented in `fmn_mt_call.h`): the 100 ms rule covers workers
  only. A shim that blocks for seconds delays the end by as much, and one that waits for a worker which has stopped never returns.
- **N7. After a failed start a counted build's later stops all answer 3**: the constants of the failed start stay (documented),
  and `live` is never 0 again (508 in GrRestart, the same number at each later stop). Test builds only.

## 7. For the planning files (not edited here)

- Design decisions: a NOTE for T1c-4: review done, M1 (worker `.gui` with flags or Console does not compile; one line), S1 (async
  token generations over a restart; FFI-e2 with R4c), S2 (worker stack fallback: one size for all workers, 32 bit default).
- Checklist: T1c-4 open items M1, S1, S2; gate: flags and Console in the hostrx MT program; `firmiana-tests/t1c4r` as a step once M1
  is in (`--fixed`).
