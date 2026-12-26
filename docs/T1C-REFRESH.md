# T1c refresh: real threads under `Concurrent` (design note)

9 Dec 2026, branch `docs/t1c-refresh` from `origin/ficus` e822b09b. Design only: nothing built or run. Refreshes the T1c parts of
`docs/T1-THREADING-DESIGN.md` (27 Nov; "T1" below) against what landed since: T1a green processes, ITER (Iter, fusion, ListFuse,
in place map), HOIST-1/1b, PERF-free (not merged: `perf/free-cells` 4ca444a5), LAZY-1, the FFI-e2 async externs, IO-c's
`fmn_loop.h`, and the GUI native reactor (`fmn_host.h`, `fmn_rx_*`). Decisions T1-D1 to D15 stand unless this note says so.
Marks: **[S]** read in the source named; **[A]** assumption or estimate.

## 1. What changed since T1, and what it means for T1c

| Change | Fact [S] | Consequence for T1c |
|---|---|---|
| T1a merged (`fmn_conc.h`) | Domains, registry, mailboxes, await, kill, `FMN_SCHED_SEED`, JS reference; ST only | The API is fixed; T1c changes only interleavings. T1a's tests are the deterministic leg of every T1c gate |
| `fmn_sched.h` is patched as text by six modules (Concurrent, Loop, ExternAsync, Io, BrowserFx, WebMisc), each with checked anchors | 102 `static` lines in `fmn_sched.h` | Turning the E2 statics into a per scheduler struct (T1-D7 (c)) collides with all six patch sets. Recommend thread-local statics instead (section 4) |
| IO-c `fmn_loop.h` | `fmn_post` (mutex FIFO + self pipe), `fmn_loop_watch`, `fmn_loop_holds`, the `FMN_TIME` split rule | This is the cross-thread inbox of the loop thread that T1-D7 asked for; T1c reuses it unchanged |
| FFI-e2 `fmn_ffi_async.h` | Completions from any thread "never touch a Firmiana value": bytes are copied into a message and posted | The precedent for the boundary rule: **foreign threads copy, Firmiana threads move or share** (section 3) |
| HOIST-1/1b | A self tail loop owning a vector tests `rc == 1` once at entry, copies if shared, then updates without tests (`ucAssumed`, fresh vectors, `firstIterOk`) | Sound under the shared flag unchanged (a flagged count is never 1). The entry test is the cheap, single place for the exclusive rule (T1-D10), so that rule is now worth doing |
| ITER-c in place map, ListFuse | More `rc == 1` reliance; no new mutation | As HOIST; an `Iter` crosses like any closure |
| Uniqueness sites | CGen: 6 (`CGen/Values.hs` 213, `Expr.hs` 335/356/389/412, `Functions.hs` 40); runtime: `fmn_vector.h` 11, `fmn_rt.h` 21, `fmn_closure.h` 17, others 11 (`->rc`) | No CGen text change is needed for correctness; the exclusive rule touches only `Functions.hs` 40 and the `FMN_VECTOR_UNIQUE_*` macros |
| PERF-free (pending) | `fmn_free_slow` chain fast path: plain `--rc` on children | MT: stop at a flagged child (one signed compare) |
| LAZY-1 | `fmn_lazy.h`: one thread; the MT force is T1c's | CAS THUNK to FORCING, waiters park, release store (LAZY-DESIGN) |
| GUI reactor | `fmn_host.h`: "no threads of its own", every call and hook on the program thread; watch 0 is `fmn_post`'s wake fd; `fmn_rx_holds` | Workers fit the reactor without new host API (section 6) |
| WASM | WASM-DESIGN Q5 decided: T1c refused on `--target=wasm` | Revisited in section 7 (question 4) |

## 2. Threads model

- **Capabilities.** N worker OS threads (default cores minus one [A], `FMN_WORKERS=n`; 0 runs everything on the loop thread), plus
  the loop thread, which keeps the app domain: `update`, every effect manager, ports, DOM, every Elm `Process`. Each worker runs
  green processes as T1a does.
- **Domains are the unit of placement** (T1-D7): a `Concurrent` process together with the Elm processes and tasks it starts.
  A domain runs on one thread at a time; its local objects are touched by that thread only.
- **Message passing only.** Values cross domains only through `spawn`, `spawnWith`, `send`, `await`, channel sends and `listen`;
  there is no shared mutable heap, because there is no mutable heap: the only physical writes are `rc == 1` in place updates and
  the lazy force.
- **Placement.** Recommend for the first MT slice: a domain is pinned at spawn (round robin over workers, or the spawner's worker
  for `spawnWith` with a hint later) and never moves. Work stealing is a later slice. The user's sieve and Gourdon code already split
  work by hand into equal parts, so pinning loses little there [A], and pinning removes the hand-over protocol from the first review.
- **Bindings.** On a worker, `sleep`, `Time.now`, `Concurrent` operations and pure code run locally; every other binding (Http,
  ports, files, async externs, an app process's kill) is posted to the loop thread and its result comes back through the domain's
  inbox, crossing like a message (T1-D7, unchanged).
- **Pure externs** (FFI layer 1) run on the calling thread, assumed reentrant (question 7).

## 3. Counts across threads: what "non-atomic" now means

The header stays `{rc:u32, tag:u16, nptr:u8, cls:u8}`. Counts stay plain `rc++` and `--rc` for every **local** object. The
invariant that makes this sound: **a local object is reachable from one domain only, and a domain runs on one thread at a time.**
Every rule below preserves it.

**Transfer at a crossing** (T1-D8, unchanged, now the recommendation for T1c-2): `send` consumes its argument; the runtime walks the
graph from the root with the generic drop's layout (`nptr` words, PAP mask, vector descriptor, lazy slot):

- `rc == 1` node: reachable only through its crossing parent, so it is **moved**: it stays local and the receiver owns it. A 64 MB
  unique `Vector` (a sieve page) arrives with count 1 and is written in place by the receiver, and HOIST's entry test passes
  without a copy.
- `rc > 1` node: still held by the sender, so it and everything under it are **marked shared** (bit 31); the walk stops at shared
  nodes and immortals. Cost O(unique part + newly shared part), no allocation; resending shared data is O(1).
- A lazy cell in THUNK state is shared like any node; its force is then the CAS of section 1.
- **Moving a domain** (stealing, later) hands over its heap by the queue's release/acquire: no count changes.

**Shared objects** use atomic counts in a signed slow path (T1-D9): `dup` is `if ((int32_t)rc >= 0) rc++ else shared_dup`,
`drop` is `if ((int32_t)rc > 1) rc-- else drop_slow`; statics and initialized globals are sticky immortals (`0xC0000000`) so
reading a global from eight workers moves no cache line. Invariant (Koka's): a shared object never points to a local one; the
walk guarantees it, and no in-place write happens on a shared object because its count is never 1.

**Deep copy** happens only where a foreign thread is involved: FFI-e2 completions, `fmn_post_json`, host-made buffers (as today).
A `Concurrent.copy` is offered only if T1c-m's walk-versus-copy row shows a case where copying wins (T1-D8 (a)).

**Freeing.** The thread that drops the last count frees the cell: a local cell into its own pool, a shared cell from another
thread's slab onto that slab owner's atomic remote list, drained at its next allocation of the class (T1-D11, mimalloc's scheme).
`fmn_live_objects` and the `FMN_STATS` counters become per thread and are summed at shutdown, so `live 0` still holds.

**Exclusive rule** (T1-D10, recommended now because of HOIST): at HOIST's entry test and in `FMN_VECTOR_UNIQUE_*`, a flagged
object whose acquire-loaded count is `FMN_SHARED|1` has one holder and no way to get another, so it is turned back to local
`rc = 1` instead of copied. That brings a vector that went through a shared phase back to in place work with one atomic load per
loop, not per update. Other uniqueness sites keep plain `rc == 1` (copy on flagged), which is always correct.

## 4. The scheduler and `fmn_loop`

- **Scheduler state is thread local in MT mode.** The run queue (`fmn_rq*`), timer heap (`fmn_tm*`), `fmn_sched_working`, the
  drop stack (`fmn_dstack`), the pool (`fmn_free_list`, `fmn_bump*`, slabs) and `fmn_conc`'s current-process state get a
  `FMN_TLS` storage class (`__thread`) through one more checked text patch applied only to MT programs; ST text is unchanged. Each
  worker therefore runs the same stepping code on its own queue. Manager, port, fx and DOM state (`fmn_mgrs`, `fmn_fxq`,
  `fmn_port_decoders`, `fmn_bx_*`) stay plain statics and are touched only by the loop thread; a debug assert on the thread id
  guards them in `FMN_CHECK` builds. This avoids rewriting the six existing patch sets into a struct form.
- **Per-worker inbox:** a mutex FIFO with a condition variable (workers do not poll fds). Items: a message for a domain, a spawned
  domain, an await or kill result, a binding result posted back from the loop thread.
- **Loop thread:** keeps `fmn_loop.h` as is; workers reach it with `fmn_post`, which already wakes `poll`. The loop's "still busy"
  rule (`fmn_loop_busy`) gains one atomic: the number of workers that are not idle, plus pending cross-thread items. A worker that
  goes idle with no timer and an empty inbox decrements it and, if it reaches zero, posts a wake to the loop thread so the T1-D13
  shutdown rule (all idle, no timers, no holds) can be decided in one place.
- **Fairness:** no preemption in pure code (unchanged). Each worker yields to its inbox after a budget of task steps; WASM-yield's
  8 ms slice (`fmn_wasm_yield.h`) is the model; default measured in T1c-m.
- **`FMN_TIME` (virtual clock):** recommend it forces `FMN_WORKERS=0`, so virtual-time tests stay deterministic; a real multi
  worker run uses real time (question 5).
- **Shutdown** (T1-D13): workers are told to stop and joined (the join is the happens-before), then the loop thread runs T1a's
  registry teardown, E2's teardown and the globals; a crash on a worker flushes stdout under the `Debug.log` lock and `_exit(1)`.

## 5. Runtime modes (T1-D12, unchanged)

ST mode is today's text, byte for byte, for every program that does not reach `Concurrent.spawn`/`spawnWith`. MT mode is chosen
by reachability, from separate runtime files. MT needs GCC or Clang (TLS); tcc builds the `FMN_WORKERS=0` form.

## 6. The reactor (GUI) case

The native reactor keeps its rule "every call and hook on the program thread": the program thread is the loop thread, and workers
never call a hook. A worker's result for the app is posted with `fmn_post`, whose wake fd is already watch 0, which the host
answers with `fmn_rx_ready(0, ...)` on the program thread [S]. So:

- No new host API. `fmn_rx_holds()` also counts busy workers, so under `FMN_TIME` the host's player waits for watch 0 before
  moving the clock, as it does for FFI completions (GUI-R4e).
- The 8 ms slice, `fmn_rx_budget`, the -3 continue and the -4 park concern the app domain only; workers keep running during a park
  (they cannot touch the DOM) and their posts wait in the queue.
- `fmn_rx_stop` stops and joins workers before the reactor's teardown. Workers are created lazily at the first MT spawn, so a GUI
  program that never spawns has no threads.

## 7. WASM: no threads

WASM has no threads in our targets (wasi-threads and SharedArrayBuffer need cross-origin isolation in browsers). What degrades:

- The program runs with `FMN_WORKERS=0`: every domain on the one thread, T1a's order, identical outputs for interleaving-free
  programs; no speed-up. MT runtime pieces are not emitted (no TLS, no atomics on the hot path).
- Q5 currently *refuses* MT on `--target=wasm`. Recommend changing it to "accepted, runs single threaded, one compile note",
  matching tcc (question 4). JS (the reference kernel `fmn_conc.js`) is the same: single threaded.

## 8. Slices

First slice startable 12 Dec (needs nothing unmerged). Implementation sessions Sonnet, reviews Opus, as for T1a. All slices
run the existing identity gates against `elmficHead` (a3b-identity, itereid, iterbid, effects, t1a, hostrx, guir5, wasm legs) and
compiled programs under the memory cap.

| Slice | Content | Size [A] | Model | Gates |
|---|---|---|---|---|
| **T1c-m** (12 Dec) | Measurement, no threads: MT count and drop variant under a macro (incl. PERF-free's chain fast path with the flag test), per-thread pool with remote free in one thread, the crossing walk vs deep copy on the T1 shapes, exclusive rule at the HOIST entry | C 400, scripts; 1 session | Sonnet; report to the user | ST identity (macro off: no text change); suite 16, gourdon, fannkuch_vec, hamnth, list chain: median and worst slowdown vs thresholds 3% / 8% |
| **T1c-1** | MT runtime files: split `fmn_rt.h` into ST pieces (identical text) and MT alternatives; counts, sticky globals, per-thread pools, remote free, per-thread stats; `runtime/test_conc.c` stress with raw pthreads | C 1,000, tests 500; 2 sessions | Sonnet + **Opus review 1** (counts, allocator) | runtime tests; TSan 0 on test_conc; ASan; ST identity |
| **T1c-2** | Crossing walk at every T1a crossing, lazy CAS, MT mode selection by reachability, `FMN_WORKERS=0` only; `FMN_CHECK` owner check (registry records each local object's domain) | C 500, Haskell 150, tests 400; 1-2 sessions | Sonnet | t1a cases equal under ST and MT-0; owner faults 0; live 0; ST identity |
| **T1c-3** | Workers: TLS patch of the scheduler, inboxes, pinned placement, posted bindings, busy count with `fmn_loop`, budget, cross-thread kill and await, shutdown and join | C 900, Haskell 100, tests 500; 2 sessions | Sonnet + **Opus review 2** (scheduler, shutdown, kill) | t1a cases with N = 1, 2, 8, run 20 times each (interleaving-free outputs); seeded shuffle; TSan 0; ASan; live 0 |
| **T1c-4** | Reactor case (holds, stop, lazy start), tcc and WASM fallbacks, docs, acceptance: a Firmiana page sieve and a Gourdon count split over domains | C 200, Firmiana 300, tests 300; 1 session | Sonnet | hostrx, guir5, guiapp; WASM legs; speed-up on 8 workers reported, not gated |
| later | stealing, bounded mailboxes, links, monitors | | | |

Order: T1c-m, then the user decides on the thresholds before T1c-1; T1c-2 can overlap the review of T1c-1.

## 9. Decisions for the user (recommendation each)

1. **Start now with T1c-m, with the user's sieve and Gourdon as the acceptance target.** Recommend yes; T1c-1 starts only after
   the measurement passes 3% median / 8% worst on ST-style programs built in MT mode.
2. **Naming.** "T1c" was also used for the T1a review fixes (`bin/elmficT1c`, the identity reference). Recommend slice names
   T1c-m, T1c-1 to T1c-4 and binaries `elmficMT*`, so `elmficT1c` keeps its meaning.
3. **Two runtime modes kept even if MT costs under 1%.** Recommend yes: ST byte identity is what every gate relies on.
4. **WASM (and JS): accept MT programs and run them single threaded with a compile note, replacing Q5's refusal.** Recommend yes.
5. **`FMN_TIME` forces `FMN_WORKERS=0`.** Recommend yes; deterministic virtual-time tests matter more than virtual time on workers.
6. **Exclusive rule now, at HOIST's entry test and the vector unique macros only.** Recommend yes, subject to T1c-m's ring row.
7. **Pure externs callable from workers (assumed reentrant), with a later `extern` attribute for thread-unsafe libraries.**
   Recommend yes.
8. **Pinned domains first, work stealing later.** Recommend yes.
9. **Scheduler state by TLS patch rather than a scheduler struct.** Recommend TLS: it leaves the six patch sets alone.
10. **Default workers = cores minus one, `FMN_WORKERS` overrides.** Recommend yes.

Proposed shared-file entries (not applied): a DONE entry for this note; WASM-DESIGN Q5 amended if 4 is accepted; checklist item
"T1m-c" replaced by T1c-m and T1c-1 to T1c-4.
