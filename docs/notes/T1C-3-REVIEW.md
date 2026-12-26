# T1c-3 review 2: soundness of the worker runtime

11 Dec 2026. Reviewed: `feat/t1c3` at acd001ad (binary `bin/elmficMT4`), the diff `498f98bf..acd001ad -- runtime compiler`,
`docs/notes/T1C-3.md`, `docs/T1C-REFRESH.md` (workers, crossing, shutdown). Branch `review/t1c3` (worktree
`ficcus-haskell-compiler-t1c3r`). No runtime or compiler file is changed; the review adds `firmiana-tests/t1c3r/` (13 programs,
`run.py`, `nq.sh`) and this note.

**Verdict.** The core of the worker design holds up: the termination rule, the inbox protocol, kill and await across threads, the
posted bindings, the registry's reclaim rule, the Lazy park and the scheduler fix 1464305e all survived the attempts below. Three
things are unsound today and must be fixed before workers are on by default (M1 to M3); four more are wrong behaviour at the end of
a program or at a crash (S1 to S4).

| | Finding | Status | Case |
|---|---|---|---|
| M1 | A `Process.Id` that crosses threads: the process is walked as plain data, counted and freed by the wrong thread | reproduced (TSan, ASan use after free, SIGSEGV, live objects) | R1PidDrop, R2PidKill |
| M2 | `Cli.exit` on a worker: the loop thread is not woken, a worker spins, the program never ends | reproduced (hang, one core at 100%) | R3ExitWorker |
| M3 | The string index cache of `fmn_ustring.h` is one global shared by all threads | reproduced (double free, abort, every run) | R11StrCache |
| S1 | The end of the program waits for a worker inside a long step (for ever if the step does not end) | reproduced (9.7 s instead of 0.05 s) | R3ExitBusy |
| S2 | A cycle of Lazy forces over two threads deadlocks silently (one thread: crash with a message) | reproduced (hang) | R4LazyCycle |
| S3 | What is posted to the loop thread after its last turn is never run nor freed | reproduced with a delay before the stop flag (live 2, exit 3) | R12ExitParked |
| S4 | A crash on a worker calls `exit(1)` beside live threads: a stdout line is cut | reproduced (5 of 32 runs) | R9Crash |

## 1. How the cases run

`python3 firmiana-tests/t1c3r/run.py --elm bin/elmficMT4 --elm-home H [--runs 10] [--only a,b] [--fixed]`

Every program is compiled `--rc` once and built three ways: `o2` (gcc -O2), `tsan` (-fsanitize=thread), `asan` (ASan + UBSan,
`FMN_NO_POOL`), all with `FMN_STATS`. Stress cases are also built with **random delays at the suspect points**: `run.py` edits the
generated C at 13 anchors (each must be found exactly once, so drift of the runtime text is reported) and inserts
`fmn_r3_delay(point)`; `FMN_R3_DELAY=<max microseconds>` turns them on, about one visit in four sleeps. The points: a post (before
the busy count, and between the count and the inbox), a worker going idle (before the decrement, and between the decrement and the
wake of the loop), the loop between its busy test and its last drain, a worker before it takes its inbox, before each delivery,
the end of a process after its state is stored, a proxy before its result is posted, the bind hook between parking and posting,
three in the Lazy force (a waiter before the mutex, a waiter between PARKED and the wait, the forcer before it stores VALUE), and
the stop (before and after the flag).

Each run goes under `systemd-run` (MemoryMax=10G, no swap) with a time limit; passing the limit is a hang. A **finding** case is
expected to go wrong on acd001ad and prints `REPRODUCED` or `not reproduced`; with `--fixed` it is judged as a stress case (clean:
ends in time, exit code and stdout equal to the `FMN_WORKERS=0` run of the same build, live 0, no sanitizer report), which is what
it must be once its finding is fixed. Results of this review: section 5.

## 2. Must fix

### M1. A `Process.Id` that crosses threads (items 3 and 4)

`runtime/fmn_mt_cross.h:33` (`FMN_MT_RECORD`) knows the records of `fmn_conc.h` only. An Elm process (`fmn_proc`, tag
`FMN_TAG_PROC`, the value of a `Process.Id`) is walked as plain data. T1c-3 lets the id cross on purpose (`FMN_MI_EKILL`,
`firmiana-tests/t1c3/src/T1c3Elm.fmn`), so three things go wrong:

1. **Marked** (the usual case: the queue or a timer also holds the process, `fmn_mt_cross.h:97`): the walk marks the live process
   and everything below it shared: its root task, its stack, the closures of its continuation and what they capture. The home
   thread keeps writing `p->root` and `p->stack` with new local objects, so a shared object points to local ones. When the other
   domain is the last holder, the generic drop runs on **its** thread (`runtime/fmn_mt_drop.h:11-20`, `FMN_MT_RELEASES`) and
   gives up plain counts of the home thread's local objects (the final `succeed` task and its value), and frees their cells into
   the wrong thread's pool lists.
2. **Moved** (the id of a process that has ended, held once, `fmn_mt_cross.h:95`): the `fmn_proc` stays local with a plain count,
   now the receiver's. Each `Process.kill` there takes plain counts on the killer's thread (`fmn_task_kill`, and
   `runtime/fmn_mt_work.h:323` `FMN_RC_DUP(&q->h)`), while the home thread gives the item's count up with a plain drop
   (`runtime/fmn_mt_deliver.h:83`) and writes `q->root`, `q->stack`, `q->seq`.
3. In both, `fmn_mt_do_ekill` reads and writes fields of an object whose owner the walk has changed.

**Reproduced.**
- `R1PidDrop` (domain A starts a child whose result `v` is also held by a grandchild that keeps counting it; the child's id is
  sent to domain B, which drops it last): ThreadSanitizer reports two plain writes of `v`'s count, B's in `fmn_free_slow`
  (`fmn_mt_drop.h:16`, release of a child) against A's `fmn_drop`; the `o2` build ends with `live 50` (the 50 cells of `v` leaked
  by the lost count) in most runs.
- `R2PidKill` (the id of an ended process is moved to B, which kills it 200,000 times): ThreadSanitizer reports the count; the
  ASan build reports heap-use-after-free in `fmn_free_slow` (the proc freed by the home thread while the killer still uses it);
  the `o2` build dies with SIGSEGV or ends with live objects, every run.

**Proposed fix** (MT text only):
- (a) `FMN_MT_RECORD` includes `FMN_TAG_PROC` (asserted from `fmn_sched.h`'s MT patch as the two conc tags are): the walk marks
  the process itself shared, whatever its count, and never walks below it. Every count of a process that another thread can hold is
  then atomic (both sides of the kill), and the continuation of a live process is no longer marked.
- (b) a process that ends gives up what it holds on its own thread: at the end of a step with an empty stack (MtSched's `t13`,
  after `fmn_mt_proxy_done`) drop `root` and the mailbox and store none, as the kill already does for root and stack. Then the last
  drop of a process by another thread finds only statics below it. (A process that still runs is always held by its own thread:
  the queue, a timer, a waiter entry or the proxy table; I found no way for user code to leave one blocked with only a foreign id.)
- Alternative to (b): a flagged `fmn_proc` that dies on a thread that is not its home is posted to its home (a new item kind) and
  freed there. More general, more code; (b) is enough for what a `Process.Id` can reach.

### M2. `Cli.exit` on a worker (item 6)

`fmn_io_exit` (`runtime/fmn_io.h:56-60`) stores the code from the calling thread and returns. With workers:
- nothing wakes the loop thread: it stays in `fmn_loop_wait(-1.0)` until some post arrives;
- IO-a's patch (`compiler/src/Firmiana/Mono/Io.hs:111`) stops **every** thread's run loop once the code is set, so a worker that has a
  queued process or a firing timer returns from `fmn_sched_enqueue(NULL)` at once with its queue not empty and comes round again
  (`runtime/fmn_mt_work.h:187-210`): it never goes idle, `fmn_mt_busy_n` never reaches zero, the wake of the loop is never posted;
- `fmn_io_code` is a plain int read by the workers and written by another thread: ThreadSanitizer reports it in any `Cli` program
  whose workers still run when the program's task ends (seen in R12ExitParked, on the loop thread's own exit).

**Reproduced.** `R3ExitWorker` (one domain ticks every 10 ms, another calls `Cli.exit 7` after 50 ms): `FMN_WORKERS=0` exits 7
after 0.07 s; `FMN_WORKERS=2` never ends (3 of 3 runs), the ticker's worker uses 2.9 s of CPU in 3 s, the loop thread sleeps.

**Proposed fix.** One stop request, used by `fmn_io_exit` in MT text (and by S4's exit): store the code with a compare-exchange
(the first exit wins), set `fmn_mt_stop_flag`, signal every worker's condition variable, and `fmn_post(fmn_mt_nop, NULL)`. The
workers then leave their loop at the next step boundary (they already do on the flag) instead of spinning, and the loop thread
wakes, sees `fmn_loop_stopped()` and tears down. Read the code through an atomic load in MT text (or let the workers test only the
stop flag in `fmn_mt_more`). This is the "smallest sound design" for the exit; the crash is S4, the wait for a busy worker S1.

### M3. The string index cache is shared by all threads (item 4)

`runtime/fmn_ustring.h:48-49`: `fmn_us_cs`, `fmn_us_ci`, `fmn_us_cb` (the last string indexed by code point, an index of it and its
byte offset) are plain globals, and in a counted program the cache holds a count of its string (`fmn_us_use`, line 52-58). Every
`String.slice`, `left`, `right`, `dropLeft`, `dropRight` and the parser kernel on a string that is not ASCII and longer than 48
bytes goes through it (`fmn_us_off`, line 78). With workers: thread A's string with thread B's index and offset gives a wrong slice
or a read past the end, and B's `fmn_drop(fmn_us_cs)` gives up a plain count of a string that is local to A.

**Reproduced.** `R11StrCache` (six domains each slice their own string in a pure loop): correct at `FMN_WORKERS=0`; at 6 workers
the `o2` build aborts in every run (glibc: `free(): double free detected`, `free(): invalid size`), ThreadSanitizer and ASan both
report. This is not T1c-3's code, but T1c-3 is what runs pure code on several threads, and none of the 16 MT cases slices such a
string.

**Proposed fix.** In an MT group the three variables are `FMN_TLS`; a thread that ends releases its cached string
(`fmn_us_release` from `fmn_mt_thread_end`, before the counters are folded). The cache's own count keeps a cached string from being
moved by the crossing walk (count above 1: marked shared), so a per thread cache stays sound when its string crosses.
I looked for other mutable globals that pure code or a worker's step can reach (every file scope variable of the MT text of two
programs, and `runtime/*.h`): `fmn_warn_copy_state` (`runtime/fmn_vector.h:112`) is written by any thread on its first copy of a
shared Vector, a benign race that ThreadSanitizer would still report (make it atomic); the rest is loop thread state, guarded, or
teardown only. Not checked: the kernels of packages (Regex, Json, Bytes, Random) for function local statics.

## 3. Should fix

### S1. The end waits for a worker inside a step (items 2 and 6)

`fmn_mt_workers_stop` (`runtime/fmn_mt_work.h:268-273`) joins, and a worker looks at the stop flag only between turns (lines 189,
202): a turn is up to 64 steps and one step runs until its process blocks. `R3ExitBusy` (the program's task ends after 50 ms while
a domain is inside a pure loop): the exit takes 9.7 s, the length of the loop (3 of 3 runs); a domain that never blocks holds the
exit for ever. The same wait holds for a worker parked on a Lazy cell. One thread does not have this case (the busy step would
block everything).

**Proposed fix.** After the stop request, wait for the workers with a deadline (a condition variable they signal when they leave,
say 100 ms). If one is still inside a step: flush stdout and stderr and `_exit(code)` without the teardown; nothing else of the
program has to run, and the teardown only serves the live count. Test builds (`FMN_STATS`, `FMN_DROP_ALL`, sanitizers) keep the
full join, so `live 0` stays checkable. Document that `Concurrent.kill` of a domain that does not block has no effect until it
does (the kill is an inbox item), which is the same lack of preemption.

### S2. A cycle of forces over two threads (item 5)

`runtime/fmn_mt_lazy.h:64-78`: a thread that finds FORCING by another thread parks. Two cells whose thunks force each other,
forced by two threads, park both for ever; the workers stay busy, so the loop waits and the program hangs without a message
(`R4LazyCycle`, 11 of 14 runs; in the other 3 one worker took both cells and the run ended with the message). On one thread the same program is the reentrancy crash with its message (`runtime/fmn_lazy.h:53`,
also at `FMN_WORKERS=0`). `docs/notes/T1C-3.md` section 5 says the cycle "loops in ST"; it crashes, so workers change the outcome
from a message to a silent hang.

**Proposed fix.** Under `fmn_mt_lazy_mu`, before the wait, record "this thread waits for the thread in `z->spare`" in a small
table (one entry per thread) and follow the chain from the forcer; if it comes back to this thread, `fmn_lazy_crash()`. Remove the
entry after the wait. Edges are added and removed under the mutex only, so the test is exact; cost only on the park path. (`spare`
is stored after the CAS: a waiter that reads 0 retries.)

The park itself is sound (item 5, argued and stressed): the waiter holds the mutex from its load of the state to its wait, and
the forcer broadcasts under the mutex only after its exchange saw PARKED, so the broadcast cannot fall between. A forcer cannot be
killed inside a force (a kill is an inbox item, taken between steps); a forcer that crashes ends the program (S4).

### S3. Posts after the loop's last turn (items 2 and 6)

After the loop thread leaves `fmn_sched_run` (an exit code is set), the workers still run until the stop flag, and what they post
to the loop thread (`fmn_post` from `fmn_mt_post_to(0, ...)`: BIND, WAKE, SEND to a channel, CANCEL, RESUME is to a worker) stays in
the post queue: never run, never freed, with the counts the items hold. `fmn_mt_workers_stop` frees the workers' inboxes and the
proxies (`fmn_mt_work.h:275-281`) but not that queue. Also `fmn_conc_teardown` stops a process that waits in a posted binding
through `fmn_mt_bind_hook(p, NULL)` (`fmn_mt_work.h:295-300`), which posts a CANCEL to a loop that will not run again.
`docs/notes/T1C-3.md` section 5 names the symptom (live above 0 after `Cli.exit`).

**Reproduced** with a delay before the stop flag is set (the window is a few microseconds without it): `R12ExitParked` (60
processes start `Console.readLine` around the time the program's task ends with code 4) ends with `live 2` and exit code 3 in 8
of 12 `o2` runs; without the delay 0 of 12.

**Proposed fix.** After the join, empty the post queue without running it: an entry of `fmn_mt_loop_item` goes to
`fmn_mt_item_drop`; FFI-e2's completions keep their own rule. In `fmn_mt_bind_hook`'s cancel path post nothing when
`fmn_conc_ending` is set (the proxy table is freed already).

### S4. A crash on a worker (item 6)

The runtime's crashes (`runtime/fmn_conc.h:156` rule O8, `runtime/fmn_lazy.h:31`, `runtime/fmn_debug.h:112`, the port decoders)
call `exit(1)` on the thread that finds them. On a worker the other threads keep running while `exit` flushes the streams; glibc's
flush at exit does not wait for a stream that another thread holds, so a line that a thread is writing under `flockfile`
(`fmn_log`, `runtime/fmn_debug.h:27`) is cut. Two threads may also call `exit` at once (a second crash, or the loop thread
returning from `main`), which the C standard leaves undefined (glibc 2.41 and later serialize it; the static musl build blocks the
second caller).

**Reproduced.** `R9Crash` (six domains log lines, a seventh breaks rule O8 after 20 ms): exit code 1 and the message every time,
no sanitizer report, no hang, but in about one run in six the last stdout line is `domain 6 line` without its value.

**Proposed fix (the smallest sound design for exit and crash, with M2 and S1).** One function for every end of the program that
is not the loop thread's return from `main`, in MT text (`#define exit fmn_mt_exit` over the MT program is enough to reach every
site without touching ST text):
1. claim an atomic "ending" flag; a thread that loses parks for ever (the winner ends the process);
2. `flockfile(stdout)`, so no thread is inside a line, then `fflush(stdout)`;
3. write the message (the caller did), `_exit(code)`: no exit handlers, no stream teardown beside live threads.

Output that other domains had not yet produced is lost, as it must be; nothing produced is torn or dropped. `Cli.exit` keeps the
orderly path (M2: stop request, the loop thread tears down), with S1's deadline as its bound.

## 4. What held (argued, and stressed without a failure)

**Termination (item 1).** The count never misses work: a post to a worker increments `fmn_mt_busy_n` before the item can be seen
(`fmn_mt_work.h:129`); a worker counts itself active before it runs its first item (line 206) and each item is taken off after its
delivery (line 110), so the count cannot touch zero between; a worker with a timer never gives up its activity (line 191-194);
the decrement to zero happens under the worker's mutex with an empty inbox, queue and heap, and is followed by a post that wakes
the loop (line 197). The loop reads zero and then drains once more (MtSched `t14`): every post to the loop thread made by a worker
before it went idle is in that drain. Posts to the loop thread are not counted and need not be: a proxy that still runs holds the
loop through its own source (a token or a watch) or has posted its RESUME (counted). No lost wake-up on the workers' condition
variables (`waiting` is set and tested under the mutex) nor on the post pipe. Lock order: worker mutex, then post mutex; the
registry and Lazy mutexes are leaves. `R5Term` (24 domains in a ring, 40 tokens, hops that sleep 0 to 2 ms so workers go idle and
wake all the time) with delays at every post, idle and drain point: no early end, no hang.

**Shutdown and join (item 2).** Items posted to a worker after the stop flag stay in its inbox and are dropped after all joins
(`fmn_mt_work.h:275-279`). A late CANCEL finds no table entry and is ignored; a late RESUME finds `timer != FMN_MT_TIMER_POSTED`
and gives its value and its count back (`fmn_mt_deliver.h:88-98`). No ABA on the CANCEL's key: the table's count keeps the process
alive while its entry exists, and BIND then CANCEL of one process arrive in order. **Sequence numbers**: `seq` changes only at a
kill, and a killed process never posts again, so a reused number cannot be met; `seq` is in fact redundant, the guard that works is
`timer == FMN_MT_TIMER_POSTED` (no path cancels the posted binding of a process that lives on: `receiveWithin`'s cancel is of a
sleep). `R7Posted` (readers in `Console.readLine` on the workers, each killed after 0 to 6 ms while stdin is fed slowly, so CANCEL
meets the proxy queued, waiting and done): clean with delays at the bind hook, the proxy's post and the deliveries. Not sound:
S1, S3.

**Kill and await (item 3).** Kill against completion: the kill is done by the home thread, which tests the state first
(`fmn_mt_deliver.h:55`). Await of an ended process: the exit value is posted back at once (line 65-69). Kill then await from one
domain: FIFO per pair of threads. A killed awaiter: its waiter entry keeps one count for the home thread, the later WAKE is dropped
by `fmn_sched_raw_send` (root none) and the count goes back on the right thread. Double resume: a blocked process has one source
of wake (the record it awaits, or its own mailbox with `waiting` set), each entry is used once. A spawn is in its thread's inbox
before the Pid exists for anyone, so no kill, send or await overtakes it. `R6KillAwait` (60 rounds: a victim, a killer that kills
twice, two awaiters on other threads of which one is killed, a second await and a third kill after the end) and `R10Churn`:
clean, with delays.

**Ownership (item 4).** Every value that changes thread goes through the walk: message (`fmn_mt_conc_msg`), spawn body and
`Killed` value, exit value (`fmn_conc_end`), the posted binding's task (count 2 at the walk, so marked, and the worker's later drop
in `fmn_sched_bind` is atomic), the proxy's result. A process pointer that travels in an item (the awaiter, the process of a
posted binding) is counted only by its home thread: the foreign side stores the pointer and hands it back. The exception is M1.
**Registries**: the sweep takes a record only at `FMN_SHARED | 1` with the state loaded after the release store; the thread that
ends a process always holds a count of the record for the whole of `fmn_conc_end` (the finish closure, the item, the operation
closure), so the sweep cannot free it under the end; a channel with undelivered messages is always held by the manager's mail or
the held list. `R10Churn` (8 domains, 3200 children, records and sweeps on every thread): clean under TSan and ASan with a delay
after the state is stored.
**The scheduler fix 1464305e**: the value is read from the task before the test, and after `r->nptr = 0` nothing reads `r->v`
again: `fmn_mt_proxy_done` runs only on the empty-stack path before it, the task is reachable only through `p->root`, the queue
holds the process during the callback, a callback cannot stop its own process (`fmn_conc_kill_entry` ends a self kill without
`fmn_conc_stop`; E2's kill is a binding, not a callback), and no process can hold its own `Process.Id` for the walk to reach its
root. A shared task (flagged count) is never "unique", so it keeps the second count. `R8SchedFix` (a fail value through `onError`,
one task value run twice, a Vector written in place by the callback, a process killed while its value waits): same output at 0, 2
and 8 workers, clean under ASan.

**Lazy parking (item 5).** See S2 for the argument; `T1c3Lazy` (16 domains force one cell) with the three Lazy delay points: clean.

## 5. Results

Machine: 16 cores, gcc, glibc 2.44. `run.py --runs 10` (sanitizer builds 3 runs per line), all cases, `bin/elmficMT4`:

| Case | Finding | Result |
|---|---|---|
| R1PidDrop | M1 | REPRODUCED: tsan 3 of 3 (data race), o2 1 of 10 (exit 3, live objects), asan 0 of 3 |
| R2PidKill | M1 | REPRODUCED: tsan 3 of 3, o2 10 of 10 (exit 3), asan 3 of 3 (heap use after free) |
| R3ExitWorker | M2 | REPRODUCED: o2 3 of 3 (hang, 10 s limit) |
| R3ExitBusy | S1 | REPRODUCED: o2 3 of 3 (9.8 to 9.9 s; the program's task ended after 0.05 s) |
| R4LazyCycle | S2 | REPRODUCED: o2 2 of 3 (hang, 20 s limit); by hand 6 of 8, the other 2 end with the reentrancy message |
| R11StrCache | M3 | REPRODUCED: o2 10 of 10 (SIGABRT x9, SIGSEGV x1), tsan 3 of 3, asan 3 of 3 |
| R12ExitParked | S3 | REPRODUCED with delays only (default 300 us): o2 4 of 10 (exit 3, live 2), asan 2 of 3, tsan 1 of 3 (race on `fmn_io_code`); without delays 0 of 16 |
| R9Crash | S4 | REPRODUCED: a torn stdout line in o2 N=8 1 of 10, tsan N=2 1 of 3, asan N=2 1 of 3, asan N=8 2 of 3 (5 of 32 runs in all) |
| R5Term | stress | ok: N=1, 2, 8; o2, tsan, asan, each with and without delays (18 lines) |
| R6KillAwait | stress | ok: N=2, 8; all six builds (12 lines) |
| R7Posted | stress | ok: N=2, 8; all six builds (12 lines) |
| R8SchedFix | stress | ok: N=0, 2, 8; all six builds (18 lines) |
| R10Churn | stress | ok: N=2, 8; all six builds (12 lines) |
| T1c3Lazy | stress | ok: N=8; o2 and tsan, with and without delays (4 lines) |

`t1c3r: 531 runs; stress lines ok 76, FAILED 0; findings reproduced 8, not reproduced 0`

A stress line is ok when every run ends in time with the exit code and stdout of the `FMN_WORKERS=0` run of the same build, `live 0`
and no sanitizer report. "Reproduced" for a finding means the runs went wrong in the way its `want` states; the counts are of this
one pass and vary between passes (R1PidDrop `o2` was 4 of 6 in an earlier pass).

The long loop is `firmiana-tests/t1c3r/nq.sh` (the six stress cases, `--runs 60`), queued in nq as `t1c3r-stress`; its result is not
in this note. After the fixes, `run.py --fixed` judges every case as a stress case.

## 6. Notes

- N1. `fmn_mt_proxy_done` takes a second count of the result before the walk (`fmn_mt_work.h:341-343`), so a posted binding's
  result always comes back marked shared, never moved: a unique Vector read by an extern on the loop thread is then reclaimed by
  the exclusive rule at its first update. Cost only; the proxy's task could give its value up as 1464305e does.
- N2. Synchronous extern tasks run on the worker that steps them (`Console.print`, `FileSystem`, user FFI). `fmn_io.h`'s are fine
  apart from `fmn_io_exit` (M2): stdio locks each call. User C code behind `extern task` must now be thread safe; FFI-DESIGN should
  say so, or offer a way to pin an extern to the loop thread (the posted path exists).
- N3. `docs/notes/T1C-3.md` section 5: "a cycle of forces across threads would deadlock (as it loops in ST)" should read "(in ST it
  is the reentrancy crash)"; and the `Cli.exit` limitation is stronger than written (M2: the program may never end).
- N4. After the join the loop thread frees cells of the workers' pools into its own lists (inbox leftovers, proxies, the
  teardown of the records). Harmless: one thread is left and the pools are released together.
- N5. `fmn_mt_ekill_hook` treats a home above `fmn_mt_nw` as local (`fmn_mt_work.h:321`); it cannot happen (ids are made by
  running threads), an assert would say so.
- N6. Not covered here: asynchronous extern tasks with user C (FFI-e2) as posted bindings, the reactor (`fmn_rx_*`), seeded
  shuffle with the delay points, `--no-rc` builds, clang, the static musl build.

## 7. Re-check (12 Dec 2026)

Read: the diff `acd001ad..92d568e0 -- runtime compiler` (binary `bin/elmficMT5`), each fix against its finding. Branch `review/t1c3`
was fast-forwarded to 92d568e0; this section and one case (`R16ExitPids`) are added, no runtime or compiler file is changed.

| | Fix | Verdict |
|---|---|---|
| M1 | the walk marks an Elm process shared and never goes below it; a process that ends gives up root and mailbox on its own thread | closed for ended and killed processes; **one path left: RM1 below (should fix)** |
| M2 | one stop request: the first code wins (compare-exchange), stop flag, workers woken, a post wakes the loop thread; `fmn_mt_more` tests the flag | closed |
| M3 | the string cache per thread, given back at the worker's end; `FMN_WARN_COPY` state atomic | closed |
| S1 | the end waits 100 ms for the workers, then flushes stdout and calls `_exit(code)`; test builds join | closed (note RN2) |
| S2 | the chain of parked threads is followed under the Lazy mutex before a park | closed: exact in both directions |
| S3 | after the join the runtime's entries of the post queue are dropped; the teardown posts no cancel; the exit code is atomic | closed |
| S4 | `exit` is `fmn_mt_exit`: one thread wins, takes stdout for at most 100 ms, flushes, `_exit` | closed (note RN3) |
| N5 | a home above the number of workers is an internal error | closed (the hook is only called by a running process's kill, never at the teardown) |
| | `--no-rc`: every Lazy cell takes the shared force | sound |
| | the mark of the running extern is per thread | sound |
| | the thread check accepts workers | sound for the builders; note RN1 for the host entries |

`run.py --fixed --runs 10` on `bin/elmficMT5` (every earlier case, judged as a stress case):
`t1c3r: 620 runs; stress lines ok 111, FAILED 0`.

### RM1 (should fix). At the stop, workers drop each other's live processes (reproduced)

The fix of M1 holds when a process ENDS (`fmn_mt_proc_done`, `runtime/fmn_mt_work.h:342`) or is KILLED (`runtime/fmn_sched.h:229`,
on its own thread by `fmn_mt_ekill_hook`): its root and stack are given up at home. A process that is only abandoned keeps them. That
happens in a worker's last lines after the stop flag (`runtime/fmn_mt_work.h:216-220`): each worker drops its run queue and its timers
itself, all workers at the same time. A sleeping or queued process whose id is also held by a process of another worker then gets its
last drop from either thread; the one that frees it walks its root and stack, which are local objects of the home thread with plain
counts, while the home thread drops its other processes that share those objects. Since the walk no longer marks below a process
(the fix), nothing down there is atomic. Before the fix the walk marked everything below a process that was not unique, so elmficMT4
does not have this race: it comes with the fix.

When: `Cli.exit` (or `port exit`) while processes made by `Process.spawn` are alive on two workers and an id has crossed. A natural end
is not affected (the workers are idle: nothing queued, no timer), nor are the domains' own processes (their records hold them until the
teardown, one thread).

**Reproduced**, `R16ExitPids` (three pairs of domains; 3000 sleepers per owner whose callbacks hold one local list; one sleeping holder
per id on the other worker; `Cli.exit 7` after 300 ms), `bin/elmficMT5`:

| Build | N=2 | N=6 | What |
|---|---|---|---|
| tsan | 3 of 3 | 3 of 3 | data race: two plain writes of a count in `fmn_free_slow`, both from `fmn_mt_worker_main`'s last lines |
| o2 | 9 of 9 | 9 of 9 | exit 3 instead of 7, `live 300` (the three lists: decrements lost) |
| asan | 2 of 3 | 3 of 3 | LeakSanitizer: the 100 cells of a list |

`bin/elmficMT4`, same case: `o2` 12 of 12 clean, no report on a count (only the `fmn_io_code` race of S3).

Effect: both sides only decrement, so a count is lost, never taken twice: a leak at the end (argued; no use after free seen). A release
build does not notice; a `FMN_STATS` or `FMN_DROP_ALL` build ends with exit 3 in place of the program's code, and ThreadSanitizer and
`FMN_CHECK` builds report it. So: should fix, not must fix.

**Proposed fix.** A worker that stops drops nothing. It leaves its run queue and timer heap in its `fmn_mt_worker`, and the loop thread
drops them after the join, where it already drops the inboxes (`fmn_mt_workers_stop`, under `FMN_MT_DOM_ALL`). While any worker runs,
every abandoned process then still has its home's count, so no other thread can be its last holder. (The other way, giving up root,
stack and mailbox of each process before its count as a kill does, is also sound, since the give-up precedes the home's own atomic
decrement, but it is more code in the worker's last lines.) `R16ExitPids` must then be clean with `--fixed`; until then the night loop
(`nq.sh` runs `--fixed`) fails on it.

### Notes of the re-check (argued only)

- RN1. `fmn_ffia_thread_check` now passes on every worker (`runtime/fmn_ffi_async.h:133`). That is right for the builders
  (`fmn_ffi_string`, `fmn_ffi_vector_alloc`: the worker's own pool). The same check guards the host entries (`fmn_ffi_reentry` of
  `fmn_port_send`, and `fmn_ffi_on_cancel`, line 331), which use loop thread state. From a synchronous extern task they are still
  refused (the per-thread mark), but a pure extern on a worker that calls one is no longer refused in a debug build and races with the
  loop thread. Misuse only; the host entries could keep the loop thread rule (`fmn_mt_self != 0` refused there).
- RN2. S1's short end skips the cancel functions of pending extern tasks, so after `Cli.exit` a user's cancel function runs or not by
  a 100 ms race with a busy worker. The file's comment says so; if a cancel must be reliable, cancel the pending extern tasks (loop
  thread state only) before `fmn_mt_finish` in the timeout path.
- RN3. The 100 ms bound on stdout gives up the whole buffer when the holder of the lock cannot go on: a thread parked on a Lazy cell
  that the crashing thread forces while it prints with `Debug.log`, or a second crashing thread that lost and waits in `pause()`
  inside `Debug.log`. Rare, and the alternative is a hang: accepted. Lines are whole because `Debug.log` writes under `flockfile`;
  `Console.print` is one `fwrite` per call, so a line made of several prints may still end in the middle, as its author wrote it.
- RN4. Crash paths that still flush without the bound and that a worker can reach: `fmn_ffi_impl.h:28` (string too long) beside the
  FileSystem out of memory paths that T1C-3.md lists.
- RN5. Checked and found sound: the proxy's last count while it steps (`fmn_mt_proc_done` after `fmn_mt_proxy_done`: the queue holds
  one); `spare` is never reset, so the spin in `fmn_mt_lazy_cycle` ends; a local cell cannot become shared during its one-thread force
  (pure code does not cross); the first marking of a process is by its home thread (an id reaches another thread only through the
  walk); `fmn_conc_ending` is written after the join only; `fmn_mt_posts_drop` keeps the foreign posts in order; a second `exit`
  (crash beside `Cli.exit`, crash beside the loop thread's end) always leaves one winner and the process ends.
