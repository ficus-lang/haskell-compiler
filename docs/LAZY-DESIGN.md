# LAZY-1: memoized `Lazy` (request 18, rev 448)

`overlay/Lazy.elm`: opaque `Lazy a` (markers `FmnLazyBuiltin`, `fmnLazyOverlay`), `makeLazy`, `lazyValue`; `.fmn` only; not in the prelude.

**Representation.** Cell: tag `FMN_TAG_LAZY 0xFFF2`, `nptr 0`, word `state`: 0 THUNK, 1 FORCING, 2 VALUE, 3 CLEARED. Force: VALUE copies the value out; FORCING crashes; THUNK sets FORCING, calls the closure, stores the value, sets VALUE, drops the closure.

**Layout.** `{ hdr, u32 state, u32 esize, const fmn_vdesc *desc, FMN_PAD32, data[] }`. THUNK: `data` holds the closure. VALUE: the value in the Vector element layout of its exact type (VecStore; Element roots in Marks); `desc` gives its reference offsets.

**Crash.** `Lazy.lazyValue: the value was needed while it was being computed (its thunk forces itself)`. C and WASM: stderr, `exit(1)`, as `fmn_todo`. JS: `throw new Error` with the same text.

**RC.** `Kernel.kernelSig`: `makeLazy "o"`, `lazyValue "b"`, the result owned (not in `kernelResultBorrowed`, Kernel.hs:294). Reuse (`cellOfPat`/`appCell`): the marker is never matched or built, so no token comes from or goes into a cell; add a guard. `lateSpec` (Rc/Walk.hs:90) handles case scrutinees only; cells use the generic drop: new cases in `fmn_is_leaf`, `fmn_free_slow`, `fmn_check_object` (fmn_rt.h). RcCheck uses the same table: no new rule, as the write is invisible outside `lazyValue`. Cells are never static.

**Threads.** ST and T1a: no preemption in pure code, so plain writes. T1c, shared cell: CAS THUNK to FORCING plus the thread id; another thread waits, the same one crashes; the value is marked shared (T1-D8) and published with a release store: the one exception to T1-D10.

**Other operations: as a function.** The JS cell is a closure, so Elm's kernels treat it as one; C matches. `==`: the functions crash after the identity test (`fmn_num.h`). `Debug.toString`: `<function>`. `compare`: type error. Ports: refused. Derive: CANNOT DERIVE.

**Shadowing.** A project or package module `Lazy` wins (`Build.crawlModule`, as Vector); recognition by marker only (E3c M1).

**Cycles.** Rev 447 is half right: elm0193 rejects a self-referential `let` value (CYCLIC VALUE) but accepts `x = makeLazy (\() -> T x)` at top level. A global is named, not captured, so a cycle needs a forced global pointing back to itself. Globals are dropped only in test builds (CGen/Program.hs:224); there `fmn_lazy_sever` first walks from the global roots and clears every VALUE cell. JS has GC.

**Tests** (C = WASM = JS output; `--rc`, FMN_STATS live 0, ASan):
1. one cell, two holders, `Debug.log` thunk: logged once;
2. never forced: no run, no leak;
3. values: Int, Float, String, Int8, record with references, custom type, Vector, function;
4. self-force, direct and through two globals;
5. top-level cycle forced: no leak, FMN_DROP_ALL clean;
6. `lazyValue (makeLazy f)`; cells in List, Dict, Vector;
7. `==`, `<function>`, derive, port, compare;
8. project or package `Lazy` wins; `.elm` import: MODULE NOT FOUND;
9. two Concurrent processes force one cell: once;
10. RcCheck fault injection covers the sites; programs without Lazy byte identical.

**Slices.** LAZY-1a: C/WASM runtime, overlay, Marks/Kernel, sever, tests on C and WASM. LAZY-1b: `fmn_lazy.js`, redirect as Firmiana.JsVector, JS legs. T1c: the CAS.

**Implementation (LAZY-1a, 6 Dec).** Layout simplified: `{ hdr, fmn_word slot, u32 state, u32 spare }`, 24 bytes. The slot holds the closure, or the value as one closure-ABI word (a struct boxed, as for Task and Concurrent), right after the header; `nptr` (1 or 0) says whether it holds a reference now. The generic walks of fmn_rt.h therefore need no new case: fmn_rt.h and the C of programs without Lazy are unchanged. No Element keying, no `desc`. Rev 454's added test (a cell forced inside another cell's thunk) is `Nested`; test 9 waits for T1c.

**Implementation (LAZY-1b, 6 Dec).** runtime/fmn_lazy.js, row `Lazy` of Firmiana.JsOverlay: a cell is a closure whose state (0 thunk, 1 forcing, 2 value) lives in its scope; the thunk is let go once forced. elm/core's own `==` and `Debug.toString` then give the function crash and `<function>`. The row emits `Basics.eq` first, so `_Utils_Tuple0` (the thunk's argument) is defined. The lazy1 step runs every program under node too: the outputs equal C's and WASM's.
