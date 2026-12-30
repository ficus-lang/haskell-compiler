# STOP-1: a limit ends a program with a message and exit code 1

A Firmiana program that reaches a limit ends as after `Debug.todo`: what it printed is flushed, one message goes to stderr, the exit code is 1. Before, these
places called `abort()`: status 134, a core dump on the user's system, a trap in WebAssembly, and about 90 of them said nothing.

**`runtime/fmn_stop.h`** stands before `fmn_rt.h` in the C of every program. `fmn_stop(message)` flushes stdout, writes the message in one piece and calls
`exit(1)`; `fmn_oom()` is `fmn_stop("Firmiana: out of memory\n")`. Both are cold, not inlined and do not return. Neither allocates.

- One thread: the library's `exit`. The reports of FMN_STATS and FMN_DROP_ALL belong to the teardown, which is not reached.
- Worker threads: `exit` is `fmn_mt_exit` (T1c-3). When the memory is used up several workers come here at once: the first one writes, the others wait
  for it to end the process (at most 2 s, then `_exit(1)`).
- WebAssembly: `proc_exit(1)`; in a page the shim throws `FmnExit` with code 1 and the instance is dead, as after `Debug.todo`.
- AddressSanitizer: the leak check is off after a stop. The switch (`FMN_CRASHING`) moved here from `fmn_base.h`.

**Through it now**: `fmn_oom` and every failed `malloc`, `calloc` and `realloc` that called `abort()` (93 places, 5 of them in C that the compiler writes); a
failed post to the loop thread; the regex step budget and backtracking stack (a failed `realloc` of that stack now says out of memory); too many effect
managers, listeners, host bindings and extern tasks in flight; no pipe, no thread, no event from the system.

**`abort()` stays**, for faults of the runtime or the compiler: FMN_CHECK, FMN_DROP_ALL, `FIRMIANA_CTE_VERIFY`, "internal:" messages, FMN_UNREACHABLE and the
`default:` of a switch that lists every case, closure arities (`fmn_closure.h`), index checks, more than 255 reference fields in an object.

Not certain, left as `abort()`: `fmn_vector_take` with an index out of range; `Vector.toWord64s` and `fromWord64s` on a vector of references;
`fmn_deep_copy` of an unknown tag; a fifth function in `fmn_loop_on_teardown`; the timer table that is full after a timer was taken out
(`fmn_sched.h`, `fmn_wasm_reactor.c`); attachments of a port message in a native GUI host (`fmn_host_rx.c`).

**Tests.** `firmiana-tests/stop` (in the gate step `allocsize`): both limits with gcc, clang, tcc, `--no-rc`, the checking builds, ASan, workers, a WASM command, a
module of the pages' kind, Windows under Wine (the budget only). `alloc-review/oom.c`: every way of the allocator, and a buffer of the runtime. The
identity steps rewrite one line of the program text (`runtime_cut.py`): the malloc check in the decoder of a port.
