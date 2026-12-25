# VEC-TASK: values held in the callback of a Task

Branch `fix/vec-task` from integ/dec35 ac710b1cb. Runtime only: `runtime/fic_sched.h` (`fic_proc_take`, `fic_sched_step`).

## The fault

    push i v = Task.succeed i |> Task.andThen (\k -> push (i - 1) (Vector.push k v))

copied the whole vector at every step, as did `Vector.set`, a record that holds a Vector, `map`, `map2`, `onError`, a step that waits for
the runtime and a process of `Concurrent`. A List or a Dict got new cells at every step. Archive revisions 906 to 913 of the bench tab.

Who held the second count: **the stack frame of the process**. `fic_sched_step` called the callback borrowed (`fic_ap1`) and popped the
frame afterwards. A closure that somebody holds keeps its captured values, so it gave `v` a new count, and `Vector.push` saw two owners.
Neither the Task value (dropped before) nor the closure call (`fic_ap1_own` hands captured values over, S6 and S7) was the cause.

## The rule

The step pops the frame first and calls the callback with `fic_ap1_own`, which consumes it. The decision is made at run time, by counts:

- a frame or a chain task (`andThen`, `onError`) with one holder gives its references on, without a new count;
- a callback with the count 1 can run only once: it hands its captured values over;
- a callback of a Task that somebody still holds, to run it again, has a higher count: it is called as before and keeps what it captured.
  So a Task that is run twice makes the copies that it needs for the run that is not the last, and gives the same result.

Handlers that the runtime calls many times stay borrowed: browser events, HTTP progress, ports, subscriptions, `onEffects`, `onSelfMsg`.

## Checks

`fbip_check.py`, rows `task-*` (single threaded) and `taskmt-*` (threads), at n, 2n, 4n; results against values that Python computes. All 20
fail with the runtime before.

| n = 4000 | allocs before | now | vector copies before | now |
|---|---|---|---|---|
| push | 20128 | 16132 | 4000 | 0 (11 growths) |
| set | 20128 | 16128 | 4000 | 0 |
| List of 100 | 416227 | 16227 | | |
| Dict of 100 keys | 39880 | 16327 | | |
| push, the loop run twice | 40130 | 32138 | 8000 | 1 |
