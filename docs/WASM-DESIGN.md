# WASM backend: design note (2026-11-29, amended 2026-11-30)

Scope: what it takes to turn the WASM spike (docs/WASM-SPIKE.md: the emitted C runs unchanged on wasm32-wasi, byte equal to
Elm, 2.2 to 3 times native) into a backend that runs effects, ports and the DOM in a host that owns the event loop. Doc only;
no compiler change. Marks: **[M]** measured for this note, **[S]** read in source or a design note, **[A]** judgement, not measured.

Read: docs/WASM-SPIKE.md and `firmiana-tools/wasm/*`, docs/E3-PORTS-DESIGN.md (D1, D8-D15), the IO design note (design/io,
IO-D10, IO-D14), docs/JS-FEATURES-DESIGN.md sections 1 and 9, docs/T1-THREADING-DESIGN.md (T1-D7), `runtime/fmn_rt.h`
(allocator, big stack), `runtime/fmn_sched.h` (`fmn_sched_run`), `runtime/fmn_ports_api.h`.

## 0. Summary

- No stack switching is needed: a waiting process is a heap task chain. The build returns to the host after each drain. No Asyncify.
- Ports reuse E3's value API; JSON text by default, raw vectors zero copy.
- The DOM is the large item: about 7 of the 12 sessions in section 8.
- Engine call stacks limit recursion to about 11K to 16K frames by default **[M]**.
- The pool allocator works on WASM; about a third of the native gap is gcc against clang **[M]**.

## 1. Effects and the event loop when the host owns the loop

**Today [S].** `fmn_sched_run` loops while timers are left, `nanosleep`ing until the earliest deadline. E3 D13 already plans `fmn_app_start` (does not block),
`fmn_run`, `fmn_poll_once(timeout_ms)` for host driven loops, and `fmn_hold`/`fmn_unhold`. IO-D10 turns the sleep into a `poll` over
watched fds. T1a green processes (T1-D7 (b)) live on the same scheduler: a process is a heap object whose continuation is a
`Task` bind chain; it waits on a binding, never inside C frames. Pure code never blocks.

**Consequence.** Whenever the scheduler has no ready work, the C stack is empty except the drain loop itself. Returning to the
host at that point loses nothing, so the WASM build needs no stack switching.

**Recommend: two execution models, one runtime.**

1. **Command** (WASI `_start`, today's `main`): `fmn_sched_run` as now; `nanosleep` maps to WASI `poll_oneoff`, so timers work under
   wasmtime and node. Used by workers, CLI programs and the gates. No change beyond W0.
2. **Reactor** (`-mexec-model=reactor`, no `main`): the host drives. Exports:

```c
double fmn_wasm_start(const char *flags_json, size_t n);   /* fmn_app_start, drain; returns the next deadline (ms) or -1 */
double fmn_wasm_tick(double now);                           /* run due timers once (fmn_poll_once(0)), drain; next deadline */
double fmn_wasm_send(int port, const char *json, size_t n); /* fmn_port_send_json, drain; next deadline */
double fmn_wasm_complete(uint32_t token, int ok, const char *p, size_t n); /* an async binding finished; resume; next deadline */
```

   The shim keeps one `setTimeout(tick, deadline - now)` and replaces it after each call. Every export returns the next
   deadline, so the shim never asks. The clock is WASI `clock_time_get`, which the shim maps to `performance.now()` plus an epoch;
   `FMN_TIME` (virtual clock) works unchanged, since only `fmn_loop_now` reads time.

**Asynchronous bindings** (Http, `Browser.Dom` tasks, file or stdin reads in a browser, FFI-e async externs): the binding calls one
import `fmn_host_start(kind, req, len, token)` and parks the process as `sleep` does today; the host answers through
`fmn_wasm_complete(token, ...)`. The token indexes a table of parked processes; kill (T1-D5) drops the entry and calls
`fmn_host_cancel(token)`. This is the same shape as IO-D10's watched fd with a callback, with the host in place of `poll`.

**Re-entrancy** follows E3 D12: an export called from inside an outgoing callback (a JS subscriber that sends straight back) runs
nested, as Elm's synchronous `sendToApp` does; `fmn_wasm_tick` from inside a drain is refused (`FMN_E_INVALID`).

**Why not Asyncify (or JSPI).** Asyncify lets C suspend mid stack by instrumenting every function that may reach an import,
costing size and speed [A: tens of percent]. Nothing of ours suspends mid stack: the scheduler, T1 included, is already a
continuation machine. JSPI serves the same purpose and is not in every engine.

**Threads.** WASM targets T1a's ST mode only. T1c's M:N needs wasm threads (wasi-threads or Web Workers with SharedArrayBuffer and
cross-origin isolation in browsers). Since T1c-4 a program that spawns is accepted: its processes run on one thread, and the compiler says so (Q5).

## 2. Ports

**Recommend: E3's C API, unchanged, behind a JS shim that presents Elm's `app.ports` object.**

- **Outgoing.** The runtime subscribes one C callback per outgoing port (`fmn_port_subscribe`), which calls the import
  `fmn_host_port_out(port, kind, ptr, len)`. `kind` = JSON text (default) or raw vector. The shim decodes the UTF-8 with
  `TextDecoder`, `JSON.parse`s it and calls the JS subscribers in order. Delivery stays asynchronous as in Elm (E2: the manager's
  `sleep 0`), so the shim schedules nothing extra.
- **Incoming.** `app.ports.p.send(v)` = `JSON.stringify`, encode into a buffer from the exported `fmn_wasm_alloc`, then
  `fmn_wasm_send`. E3 D8's decode failure text (Elm's `Json.Decode` text) is what the shim throws, as Elm does.
- **Port ids.** The generated code exports a table (port name, direction, payload kind) as a custom section or a function returning
  JSON; the shim is generic, not generated per program.
- **Flags.** `Elm.Main.init({ flags })` = stringify, `fmn_wasm_start`.

**Value encoding: JSON text against raw buffers.** JSON text costs a stringify and a parse per side, but it is exactly Elm's
port semantics, reuses E3's tested parser and printer (`fmn_json.h`, L20, D5's `JUINT`), and needs no second encoder in JS. A
binary encoding of the `fmn_hv` tree saves the text step [A]; defer it until E3's D16 benchmark under wasmtime says it matters.

**Raw vectors (E3 D9).** A port whose payload type is a numeric `Vector` (top level only) crosses as `(elem, ptr, len)`:

- outgoing: the shim makes a typed array on `memory.buffer` and **copies** it (`slice`) before returning, because any later call can
  grow memory and detach the view; a borrowed view with explicit release is an option for very large buffers (later);
- incoming: `fmn_wasm_vector_alloc(elem, n)` returns the data pointer; JS fills a typed array view and calls `fmn_wasm_send` with a
  handle. Zero copy into the vector.
- Until G30 `Vector Word8` is 8 bytes per element (E3 D10): the staging buffer of D10 serves both directions, one widening pass.
- A vector inside a record crosses as a JSON array (one copy), as in E3 D9's rule for non-raw payloads.

`Int64`/`Word64` in ports keep E3 D5's rule (JSON number exact to 2^53, error above); JS-FEATURES Q6 must agree.

## 3. DOM

**Today [S].** HTML programs on the JS backend equal Elm's (playability audit); the C path has no Browser or VirtualDom kernel.
Elm's `VirtualDom.js` is 1589 lines and `Browser.js` about 460. The WASM backend shares the C path, so it has neither.

**Recommend: view and diff inside WASM, a batched patch list in linear memory, a generic JS shim that applies it.** Running view
in JS would require the model to cross every frame; rejected.

- **Nodes in C.** VirtualDom node kinds as runtime heap objects: text, node, keyed node, custom, tagger (`Html.map`), thunk
  (`Html.Lazy`, reference equality on arguments, which is pointer equality in C), with Elm's organized facts (attributes,
  namespaced attributes, styles, properties, events). Kernel functions written as C kernels, like `fmn_json.h`.
- **Diff.** A port of `_VirtualDom_diff` with Elm's patch kinds and order (redraw, facts, text, thunk, tagger, remove-last, append,
  remove, reorder, custom) and its index scheme for node addressing, so the resulting DOM equals Elm's. Recursion depth is DOM
  depth, which is small.
- **Patch protocol.** One buffer per frame: opcodes with node indices, strings as (offset, length) into the same buffer,
  event handler ids. The shim walks it once (`_VirtualDom_applyPatches`), creating elements, setting facts, inserting, removing,
  reordering. One import call per frame: `fmn_host_patch(ptr, len)`.
- **Rendering cadence.** Elm's `requestAnimationFrame` stepper: `update` marks the model dirty; the shim's frame callback calls an
  export `fmn_wasm_frame()` that runs view, diff, and the patch import.
- **Events.** The shim adds one listener per (node, event) as Elm does; the listener calls `fmn_wasm_event(handler, ev)`, which runs
  the decoder synchronously (Elm decides `stopPropagation` and `preventDefault` from the decoded value, so it must be synchronous).
  The event object cannot be serialized (cycles, size). **Recommend a host handle node kind in `Json.Value`**: the event is put in a
  JS side table, C gets its index, and `Json.Decode` on that node reads fields through imports (`fmn_host_field(h, name)` returning
  a kind and a scalar, a string or a new handle). Handles are released when the event returns. `Json.Value` kept beyond the event
  (`Decode.value`) is copied into a tree at that point [A: rare in practice].
- **Browser.** `sandbox`, `element`, `document` (title), `application` (`pushUrl`, `replaceUrl`, `back`, `onUrlRequest` link
  interception, `onUrlChange` via `popstate`), `Browser.Events` (document and window listeners, animation frames), `Browser.Dom`
  (focus, blur, viewport, element: asynchronous bindings of section 1).

**Size [A].** C virtual DOM about 1500 to 2000 lines, Browser kernels in C about 500, shim about 700 lines of JS, and a
differential harness (section 7): about 7 sessions.

## 4. Engine stack depth

WASM has two stacks: the **shadow stack** in linear memory (size set at link time, holds address-taken locals and by-value
structs) and the **engine call stack** (WASM frames on the host thread, not configurable in a browser).

**Measured [M]**, `g(n)`: non-tail recursion returning a 16 byte struct (as a Firmiana tuple), clang -O2, shadow stack 64 MB:

| engine | default limit | on overflow | raised |
|---|---|---|---|
| wasmtime 29 | about 10,900 frames | trap `call stack exhausted`, exit 134 | `-W max-wasm-stack=32MB`: about 699,000 frames |
| node 21 (WASI) | about 15,700 frames | `RangeError: Maximum call stack size exceeded`, exit 1 | `--stack-size` above the OS thread stack segfaults (exit 139); works with `ulimit -s unlimited` |
| native (1 GB big stack) | millions | SIGSEGV | `FMN_STACK_MB` |

Browsers: fixed, assumed close to node's [A]. A tail recursive `f(n)` became a loop and ran to 2^24 on both engines.

**Recommend.**

- Shadow stack **8 MB**, not 64 MB: the engine limit binds at 11K to 16K frames, so 8 MB allows 500 bytes per frame, and with
  `--stack-first` the stack is part of initial memory that a browser must reserve (Q2).
- **Overflow is fatal for the instance.** After a trap the runtime's state (counts, a half done `update`) is unknown. The shim
  catches it, reports "stack overflow in Firmiana code (WASM engine limit)", and refuses further calls, as Elm's crash does.
- **Library kernels must not recurse on data size** on WASM: list folds, `Json` encode and decode of deep values (`fmn_json.h`
  depth is guarded by the big stack test today [S]), `Debug.toString`, derived `compare`/`hash`. Elm's own `List.foldr` bounds
  depth (switches after 500); the C kernels must be checked to the same standard (W1).
- **T3 small stack mode** (named in the T5 note, not designed yet) is the real fix for user code: generated code that turns
  non-tail recursion into heap continuations or bounded loops. WASM, browsers and the T5 harness are its users; T3 should be
  designed with a WASM target of 10K frames.

## 5. Allocator

**Today [S].** `fmn_alloc` serves objects up to 256 bytes from size class free lists carved from 1 MB slabs; only slabs and larger
objects (big vectors, long strings) reach `malloc`. On WASM, `malloc` is wasi-libc's dlmalloc on `sbrk`, which is `memory.grow`.

**Measured [M]** (ms, best of 5, whole process; load average about 2.5; native gcc -O2 is the spike's reference):

| build | nbody | bintree |
|---|---|---|
| native gcc -O2 | 278 | 188 |
| native clang -O2 (the WASM compiler) | 381 | 248 |
| native gcc, `-DFMN_NO_POOL` | 381 | 617 |
| wasmtime | 620 | 461 |
| wasmtime, precompiled (`wasmtime compile`) | 606 | 464 |
| wasmtime, precompiled, `-mbulk-memory` | 624 | 464 |
| wasmtime, precompiled, `-DFMN_NO_POOL` | 816 | 661 |
| wasmtime, clang `-O3` | 605 | 446 |
| wasmtime, `-msimd128` | 610 | 460 |
| node WASM | 821 | 370 |
| node WASM, `-mbulk-memory` / `-DFMN_NO_POOL` | 819 / 1659 | 373 / 622 |

Reading:

- The pool already works on WASM: without it, dlmalloc costs 1.35 to 2 times. A new size class allocator is not needed.
- **About 1.35 of the 2.2 to 2.5 gap is gcc against clang** on the same C. Clang native to wasmtime is 1.6 (nbody) and 1.9 (bintree).
- Not the cause: module compilation (precompiled is the same), `memory.copy`/`fill` (bulk memory), auto vectorization (SIMD),
  `-O3`. Output stayed equal to golden in all builds.

**Measurement plan for the rest (W4, half a session).** (1) wasmtime `--profile=perfmap` with `perf` on nbody and bintree
against the clang native profile. (2) Count `call_indirect` (closure calls) and shadow stack traffic (`__stack_pointer` loads
and stores) in the hot functions with `wasm-objdump -d`. Hypotheses [A]: records and tuples passed through the shadow stack
instead of registers (nbody's bodies); closure calls; refcount updates without x86 addressing modes. (3) If (2) shows shadow
stack traffic, try small structs as scalars in generated code (a codegen change, decided then). (4) Compare clang 17 with the
pinned wasi-sdk's clang.

**Measured (W4)** [M] (2026-11-30; wasmtime 29.0.1, wasi-sdk 34 = clang 23, native clang 17; ms best of 5 whole process,
4 GB cap; tools in `firmiana-tools/wasmprof/`). Profiles (`perf -e
cycles:u`, `wasmtime --profile=perfmap`), millions of user cycles:

| function | native clang | wasmtime | ratio |
|---|---|---|---|
| bintree `f8_itemCheck` | 354 | 1044 | 2.95 |
| bintree `fmn_drop` (with free) | 441 | 786 | 1.78 |
| bintree `f6_bottomUp` | 270 | 377 | 1.40 |
| bintree total | 1091 | 2248 | 2.06 |
| nbody `fmn_drop` | 734 | 921 | 1.25 |
| nbody `f16_set` (Array.set) | 550 | 783 | 1.42 |
| nbody `f8_run` | 409 | 519 | 1.27 |
| nbody `fmn_ja_map` (inlined natively) | – | 238 | |
| nbody total | 1761 | 2566 | 1.46 |

Causes:

1. **`br_table`.** Clang lowers the tag test to `br_table`; Cranelift emits a clamped jump table and an indirect `jmp`
   where native has two compares. With `-fno-jump-tables`, `itemCheck` drops from 1044 to 558
   (bintree -27%, SieveStream -10%, the rest within ±4%; neutral under node).
2. **Engine overhead per call and per access** (the rest, 1.25 to 1.45): every Cranelift function entry checks the stack
   limit (two dependent vmctx loads) and reloads the heap base, and every access zero-extends the 32-bit address. `fmn_drop` is
   625 x86 instructions against 366 native.
3. **Hypotheses.** *Shadow stack: refuted.* `fmn_drop`, `itemCheck`, `bottomUp` and `run` have no frame. nbody's frames come
   from the runtime's `fmn_word` union passed by value (`fmn_ja_set`), not from records. The multivalue ABI (`-mmultivalue
   -Xclang -target-abi -Xclang experimental-mv`, structs and unions as scalars) removes the frame from 40 of 48 nbody functions:
   -2%. *Closure calls:* one `call_indirect` in the hot set (`fmn_ja_map`, per Array element). The cost is
   that `fmn_ja_map` is not inlined (9% of nbody). *Refcounts without addressing modes:
   refuted.* Cranelift uses base+index+displacement and read-modify-write on memory (10 in `fmn_drop`, 6 native); the extra
   cost is item 2.

All runall programs (`variants.py`; 16 tests, all equal to golden), ratio to the base build, median of the 8 compute programs:

| build | median | BinaryTrees | NBody | SieveStream | Fannkuch |
|---|---|---|---|---|---|
| base (wasmtime, ms) | 1.00 | 500 | 551 | 113 | 1167 |
| clang 17 to wasm32 | 1.01 | 0.97 | 1.03 | 1.05 | 1.00 |
| `-fno-jump-tables` | 0.98 | 0.73 | 1.01 | 0.90 | 0.99 |
| multivalue ABI | 0.97 | 0.97 | 0.98 | 0.93 | 1.01 |
| wasmer 5.0.4 | 1.00 | 0.93 | 1.00 | 0.96 | 0.97 |
| native clang 17 | 0.70 | 0.50 | 0.68 | 0.54 | 0.73 |
| native gcc | 0.60 | 0.39 | 0.52 | 0.52 | 0.68 |

**Compiler version:** no effect. wasi-sdk's clang has no x86 backend; the system clang 23 stood in natively: nbody 353 / 356
ms, bintree 226 / 229 against clang 17. **wasmer**: same output everywhere, equal on compute,
startup programs 3 to 9 ms slower; now a report-only leg of `wasm-bench` (`wasmer/wasmtime`, never
compared with the baseline).

**Recommendation, by expected gain:** (1) add `-fno-jump-tables` to the section 6 WASM flags. A one-line toolchain
change, not codegen; gate it with attach-wasm and wasm-bench.
(2) Inline `fmn_ja_map` (and small closure-calling kernels) on WASM: at most 9% of nbody. (3) **No slice for small structs as
scalars:** the multivalue ABI is an upper bound for it and gains 3% at the median. Revisit if a record-heavy profile
shows frame traffic. (4) The remaining 1.3 to 1.45 is engine cost; no action.

**Done (W4b)** [M] (2026-12-01): `-fno-jump-tables` is in the release WASM flags (command, reactor, shim; not `--debug`).
Generated C is unchanged (no identity entries), native machine code identical. wasmtime, ms before/after: BinaryTrees
483/360, Sieve 28/18, SieveStream 113/101, WordFreq 166/159, SievePQ 56/50, NBody 547/543, the rest within ±4%.
Ratio to native clang, compute median 1.41. Item (2) measured void: `fmn_ja_map` always inlined, NBody 545 against 543 ms. Its cycles move into
the callers: the 9% was the loop's closure call per element, not the call, so the change was dropped. Hand-written C
sieve (`primesbench_macro.c`, 15000 loops, same flags): native clang 4888 ms, wasmtime 6357 (1.30), wasmer 6369 (1.30).

**Memory growth.** Link with `--initial-memory` of shadow stack plus 16 MB and let dlmalloc grow in 1 MB slab steps; memory never
shrinks, which matches the pool (it never returns slabs either). wasm32 caps at 4 GB; set `--max-memory=4GB`. The shim must
re-create typed array views after any call that may have grown memory (section 2).

## 6. Toolchain

**Recommend:**

- **A pinned wasi-sdk release** (clang, wasm-ld, compiler-rt builtins and the wasi-libc sysroot together), found through
  `WASI_SDK_PATH`; `fmn make --target=wasm` checks the version file and says clearly what is missing. This removes the spike's
  `-nodefaultlibs` workaround (it lacked compiler-rt; `long double` and `__int128` need it) (Q6).
- **Flags:** `--target=wasm32-wasip1 -std=c99 -O2 -fno-jump-tables -ffp-contract=off -DFMN_NO_BIG_STACK -Wl,--stack-first -Wl,-z,stack-size=8388608
  -Wl,--max-memory=4294967296`, plus `-mexec-model=reactor` and `export_name` attributes for the reactor. `FMN_NO_BIG_STACK` is
  implied by the target (no threads; the stack is set at link time).
- **Ship:** `fmn make --target=wasm --output=app.wasm` writes `app.wasm` and `app.mjs`. `app.mjs` is the generic shim (one ES
  module: loader, the WASI subset the runtime calls (`fd_write`, `clock_time_get`, `random_get`, `proc_exit`, empty args; about
  100 lines), scheduler glue, ports, later the DOM applier). No WASI polyfill dependency.
- **wasm-opt** optional (`--opt`): 13% smaller, no speed change (spike). Run it when found, never required.
- **wasm2js: fallback only**, not a gate: it needs `i64` lowering (every `Int` is 64 bit), is slow [A], and every engine we
  target runs WASM. Only clang builds WASM (not gcc or TinyC).

**Semantics.** A WASM program runs the C runtime, so `.fmn` programs get Firmiana semantics (derive, `Vector`, sized ints, Firmiana
kernels), not the JS backend's Elm kernel choices of JS-FEATURES Q1. Elm programs print the same as native C, which equals Elm.

## 7. Gates

- **WASM golden step** (W0): `run_all.py --wasm` builds every target with the section 6 flags and runs it under wasmtime with the
  default `max-wasm-stack` (so depth problems show), comparing with `targets/golden` exactly as the native step does, including
  exit status 0 = no live object. Also the worker tests that use ports and timers through the command build. node as a second
  engine in the full run only.
- **Benchmark step** (W0): `bench.py` over all targets: wasmtime against native clang and native gcc, node against wasmtime; a
  baseline JSON, flag a ratio that worsens by more than 15%. Not blocking (a loaded machine).
- **Reactor and ports** (W2): a node script per port test drives the reactor through the shim and compares the port log with the
  JS backend's on the same program.
- **DOM** (DOM-a onward): a headless DOM (jsdom, Q4) runs elm0193's JS and the WASM build of the same program with the same
  scripted events and compares `outerHTML` and the port log after every step.

## 8. Slices and questions

| slice | content | sessions [A] | depends on |
|---|---|---|---|
| W0 | pinned wasi-sdk, `fmn make --target=wasm` (command), flags, `run_all --wasm`, bench step | 1 | DX0 |
| W1 | wasm32 audit: size assumptions in the runtime and codegen (pointers, `size_t`, Word8 slots, hash widths, `fmn_json` depth guard, recursive kernels); all targets and the attach C programs under wasmtime | 1 | W0 |
| W2 | reactor exports, deadline protocol, async binding tokens, `app.mjs` with the WASI subset, ports as JSON, flags | 1.5 | W0, E3 |
| W3 | raw vector ports, `fmn_wasm_vector_alloc`, host handle `Json.Value` node | 1 | W2 |
| W4 | gap profile (measurement only, section 5) | 0.5 | W0 |
| DOM-a | VirtualDom nodes and facts in C, `toHtml` string render, differential on static views | 1.5 | W1 |
| DOM-b | diff, patch protocol, shim applier, rAF frames, `Browser.sandbox`/`element` | 2 | DOM-a, W2 |
| DOM-c | events through host handles, `Html.map`, `Html.Lazy`, keyed nodes | 1.5 | DOM-b, W3 |
| DOM-d | `document`, `application` and navigation, `Browser.Events`, `Browser.Dom`; jsdom gate over the HTML examples | 2 | DOM-c |

Total about 12 sessions; W0 to W4 (5 sessions) give a usable WASI and embedding backend without the DOM.

**Questions for the user.**

- **Q1.** Order: WASI and embedding first (W0 to W4), the DOM after the JS-features slices? *Recommend yes.*
- **Q2.** Shadow stack default 8 MB (engine limits bind first) rather than the spike's 64 MB, with a `--stack` option?
  *Recommend 8 MB.*
- **Q3.** Port encoding: JSON text by default, raw path only for top level numeric `Vector`s, binary tree encoding deferred to
  a measurement? *Recommend yes.* **Decided otherwise (2026-11-30), see section 9.**
- **Q4.** Allow jsdom (pinned, a dev dependency inside `firmiana-tools/` only) for the DOM gate? *Recommend yes* over a hand
  written DOM model.
- **Q5.** WASM runs T1a's ST mode only; T1c (M:N) refused on WASM until requested? *Recommend yes.* **Decided (2026-11-30), see section 9.**
- **Q6.** wasi-sdk pinned by version and found through `WASI_SDK_PATH`, never vendored in the repository? *Recommend yes.*
- **Q7.** Event decoding through host handles (lazy field reads) rather than serializing a whitelist of event fields?
  *Recommend handles:* a whitelist breaks user decoders that read uncommon fields.
- **Q8.** Overflow and other traps end the instance (Elm style crash) rather than trying to recover the last model?
  *Recommend end;* the runtime state after a trap is not trustworthy.

## 9. Decisions since this note was written (2026-11-30)

These override the recommendations above where they differ.

- **Q3, port encoding (decided).** A numeric `Vector` *anywhere* in a port payload (not only at top level) reaches JS as a
  typed array, copied out of linear memory. Incoming ports accept either a typed array or a plain JS array in those positions.
  The wire encoding is JSON text plus vector attachments: the runtime prints the payload as JSON with a placeholder in each
  vector position and passes the vectors' `(elem, ptr, len)` alongside; the shim parses the text and splices the typed arrays
  into the placeholders (incoming: the reverse). Payloads typed `Json.Value` keep E3 D9 (plain JSON, no attachments). The
  raw-vector bullets of section 2 are replaced by this rule; W3 implements it.
- **W3 wire format (as built, 2026-11-30).** Element kinds are `enum fmn_el` (I8 I16 I32 I64 U8 U16 U32 U64 F32 F64).
  - *Out:* import `port_out(port, text, n, att, natt)` (the W2 import, extended): `att` holds `natt` triples of u32
    `(elem, data, length)`; the text has the JSON string `"\udfffK"` at the K-th vector. A Firmiana String is valid UTF-8, so no
    user string parses to one starting with a lone low surrogate. The shim copies each vector with `memory.buffer.slice` (Int:
    one rounding to Float64Array) and splices it in with a `JSON.parse` reviver, before any subscriber runs.
  - *In:* `fmn_wasm_ports()` gives `[id, name, dir, desc]` (`desc`: the payload's type description of `fmn_pd_explain`).
    The shim walks the value by `desc`. At a numeric Vector position it takes a typed array or a plain Array, checks each
    element (a typed array of exactly the kind: no check), copies into `fmn_wasm_vector_alloc(elem, n)` /
    `fmn_wasm_vector_data(h)`, and writes the integer literal `18446744073709551615 - 10K`. `JSON.stringify` never writes it
    (a Number has at most 17 significant digits, so a 19 or 20 digit integer ends in 0; these end in 5). A BigInt standing
    at a Vector position is written as a Number. `fmn_wasm_send(port, text, n, hs, nh)` consumes the handles (also on
    failure); C replaces such a literal by its handle only at numeric Vector positions of `desc`. If an element fails the check,
    the array goes as JSON, so the program's decoder gives Elm's List text. If the encoder throws, the shim releases the handles
    (`fmn_wasm_vector_free`).
  - Narrow kinds (Word8 until G30) use E3 D10's natural-width staging: one pass each way.
  - `Json.Value`: plain JSON. A typed array inside one becomes an array of its numbers (Word64 exact through
    `JSON.rawJSON`), as the C host interface does; Elm's decoder would refuse it (JS-VECTOR Q5).
  - Records arrive in Elm's field order (name length, then bytes).
  - Test builds only (`FMN_DROP_ALL`): the export `fmn_wasm_finish` ends the program, for the leak check.
- **Q5, threads (decided).** Single-threaded now (T1a ST mode only). T1c-4: `Concurrent.spawn` is accepted and runs on one thread, with one compile note. Web Workers (and wasi-threads) later, when there is a user.
- **JSON nesting limit.** 500 on wasm32 (the engine stack binds before the native limit); native keeps its limit.
- **Target from the output name.** `--output=NAME.wasm` implies `--target=wasm`.
- **Output kind from `main`.** Chosen after type checking, from the type of `main`: Browser programs or `Html` give
  `index.html`; `Cli.program` gives a native executable (or `.wasm` with the WASM target); a plain worker gives `index.html`.
  `--output` overrides the choice.
- **`--debug` (rev 273 rule).** `--debug` means `-O0 -g` for executables, `.wasm` and `.mjs`; it is refused only for `.c`
  output; with `.html`/`.js` output it builds JS with Elm's Debugger (also once HTML defaults to WASM).
- **Refused in browser programs.** `FileSystem`, `Cli` and stdin are compile errors in a program whose output is a browser page
  (at DOM-b).
- **W2 as built.** `--output=NAME.mjs` gives the reactor `NAME.wasm` and the shim `NAME.mjs` (`await init({flags, env, stdout,
  stderr, wasm, hosts})` returns `{ports, stop, debug}`). Every export that can run the program returns the next deadline as a
  delay in ms (-1: no timer, -2: failure; then `fmn_wasm_error_code`/`fmn_wasm_error`); the shim keeps one `setTimeout`. Port
  values cross as JSON text (vectors: W3). The generated C is included unchanged (macro renames in `fmn_wasm_reactor.c`).
- **W2b, asynchronous bindings as built.** A host binding (kind and request, Strings) calls the import
  `firmiana.host_start(kind, klen, req, rlen, token)` and parks its process as `sleep` does; the export
  `fmn_wasm_complete(token, ok, p, n)` resumes it (ok = 1: the result String, ok = 0: the task fails with it) and returns the next
  delay. A token is `(generation << 16) | slot`; a slot's generation moves on each time it is freed, so an answer to an unknown,
  cancelled or already answered token is ignored and counted (`fmn_wasm_host_ignored`), never -2. Kill (T1-D5) frees the slot and
  calls `firmiana.host_cancel(token)`. `complete` inside a drain is refused (`FMN_E_INVALID`); the shim answers on a later microtask,
  maps resolve/reject to ok 1/0, an unknown kind to "no-host: K", and on cancel aborts the handler's `AbortSignal` and drops
  its answer. `fmn_wasm_stop` (shim `app.stop()`) cancels the pending bindings, drops the timers and runs the program's own native
  teardown, so FMN_STATS/FMN_DROP_ALL work on reactors. Native C is unchanged (its host is IO-D10's poll loop, later); the only way
  to a host binding today is the test-only module `FirmianaWasmHostTest` (WEB-http, DOM and FFI-e2 add kernels and `hosts` handlers).

- **WEB-html as built (2 Dec).** `terminal/src/WebHtml.hs`, the output `Page` of `Make`. `--output=NAME.html --target=wasm` gives
  NAME.html, NAME.mjs (the shim) and NAME.wasm; the page imports `./NAME.mjs` as a module (serve the directory: browsers refuse a
  module or a fetch from file://). `make` without `--output`: main's type decides after the build (`Generate.rootMains`: a
  Cli.program's message type is `Cli.Msg`). A Cli.program gives the executable NAME in the current directory, NAME the entry's
  file name (src/Main.fmn: `Main`; `Main.exe` on Windows; `Main.wasm` with `--target=wasm`); on the WASM page's build it switches
  at once (same C), after a JavaScript build (no wasi-sdk, `--debug`, `--target=native`) `make` runs again with `--output=NAME`.
  Several entries with a Cli.program among them, or a directory named NAME, are errors. Any other program gives `index.html`: with a usable wasi-sdk the WASM page with the shim and the .wasm (base64)
  inside one module script, so it opens from file:// as Elm's does (the reactor stays in `elm-stuff/firmiana-web/`); without one,
  Elm's JavaScript page and the notice `Notice: no wasi-sdk found ...` on stderr. Elm's JavaScript page also for `--debug` (rev
  273, also with `--output=NAME.html --target=wasm`), for `.elm` entries (byte identical to elm0193's) and `--target=native`;
  several entries keep Elm's `elm.js`. An `.elm` entry gets the WASM page with `--target=wasm` (`--output=index.html` for
  separate files, or no `--output` for the embedded page); its trace equals elm0193's. The page is Elm's sandwich (title, `<pre id="elm">`, the Initialization Error display) and
  sets the global `app` once init resolves (Elm's `var app`). Size (wasi-sdk 34, -O2): BEBasic 555 KB (.wasm 378 KB, base64
  504 KB, shim and page 52 KB) against Elm's 123 KB (122 KB --optimize); BDoc 569 KB vs 125 KB; BApp 598 KB vs 118 KB. Tests:
  `firmiana-tests/webhtml/run.py` (gate step webhtml, 27 cases; `drive.mjs page` loads whole pages in jsdom).
- **R2 runtime review (2 Dec 2026), WASM-yield and DOM.** (1) Concurrent's O9 hold check also sees an FX mail that WASM-yield
  deferred (`terminal/src/WasmYieldO9.hs`, `fmn_wasm_yield_fx_to`). (2) A Browser.Events event stays live per event until the
  manager has decoded it (`runtime/fmn_bx_live.h`; `dom_more(id, ...)`, import `dom_end(id)`), across budget stops; no settle without
  a budget. (3) A draw asked for during a draw runs after it (`fmn_browser_drawing`), and the shim runs `fmn_wasm_frame` through
  `call()`. (5) The DOM exports share the entry prologue (`runtime/fmn_wasm_entry.h`). **Note:** a frame can draw while work a budget
  stop left is queued (`updateIfNeeded` does not wait for it), so a page may show a model that Elm's synchronous drain would never
  paint; this is cosmetic and kept (the next frame shows the settled model).
