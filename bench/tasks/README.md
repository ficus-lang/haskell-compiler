# BENCH-MT tasks: process switches and spawns

Set `tasks` of `bench/harness/benchtime.txt` (job `benchtime-tasks`). Each program is in Firmiana (the `Concurrent`
module) and in Haskell (`forkIO`, `MVar`), at 1 and 8 threads; the output is the same text, checked by the harness.

| program | what | N | output |
|---|---|---|---|
| `pingpong` | two processes: the pinger sends `Ping k reply`, the ponger answers `k + 1`, N rounds | 2000000 | `pingpong rounds=N sum=S` |
| `spawn` | N processes that do nothing, then wait for all of them | 1000000 | `spawn count=N done=N` |

Build: `python3 bench/tasks/build.py --dir DIR --compiler bin/elmficHead` (GHC `-O2 -threaded -rtsopts -j1`, run with
`+RTS -M6g`). `python3 bench/tasks/rates.py benchtime.json` prints the rates: switches per second is
2 x N / median seconds for `pingpong` (a round is two switches), spawns per second is N / median seconds for
`spawn`; the peak memory is the peak RSS the harness records (`peak_rss_kib`).

Threads: 1 pins to one core. Firmiana gets `FMN_WORKERS=0` at 1 (everything on the loop thread, no handoff at all),
`FMN_WORKERS=8` at 8; Haskell gets `-N1` and `-N8`.

## Where Firmiana and Haskell are not equivalent

- **What a process is.** A Firmiana process is a task of the run time's scheduler with a typed mailbox (`Address`,
  `Mailbox`, `Pid`); `await` returns an `Exit` (done, failed or killed). A GHC thread is a green thread and an `MVar`
  is a one-slot box. In ping-pong the strict alternation hides the difference in capacity (an unbounded mailbox
  against one slot); in a program where a sender runs ahead it would not.
- **Spawn and wait.** Firmiana: `spawn (Task.succeed ())` and `await` on each `Pid`. Haskell has no `Pid`: each thread
  signals its own `MVar` and the parent takes them in turn, so a Haskell spawn also allocates one `MVar` per thread
  and the parent keeps a list of them, as the Firmiana parent keeps a list of `Pid`s. Peak memory counts both.
- **Messages.** Firmiana `Ping` is a reference counted heap object, sent by moving it into the mailbox; the reply is an
  `Int` through a mailbox. Haskell's `Ping` is a garbage collected value. The Firmiana run needs no collector; GHC's
  copying collector and its `-N` parallel collection are part of its time, as they are in real use.
- **Where the parent runs.** The drivers are processes too (`forkIO` in Haskell, as the main thread is bound to an OS
  thread and a switch to it costs more); in Firmiana the program's main task is a process of the same scheduler.
- **At 8 threads** both runtimes may move a process to another worker or capability on each wake; the harness pins
  the whole program to eight cores, not each process. The scheduling policies differ (work stealing and wake-up
  rules), so a difference at 8 threads is a difference of policy, not of the language.
- **Tail calls.** The Firmiana loops are tail calls in tasks; the Haskell ones are loops in `IO`. Neither grows a stack.
- **Not measured:** the cost of a failing or a killed process, `receive` with a timeout, many senders to one mailbox.
