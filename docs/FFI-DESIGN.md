# F1: the C FFI (design note)

Design session (Opus 5.5), 27 Nov 2026, branch `design/ffi` from `ficcus` `89e215a2`. Read only: no code, nothing built or run, no
shared doc edited.

**Read:** E3 D1-D3, D6, D9, D10, D12; T1-D2, D12-D15; T1A-NOTES 1, 8-11; EFFECTS-DESIGN 1.4, 1.5, 3.5, 3.6; decisions lines 122,
134-136, 414-418, 605, 695, 707. **Marks:** **[S]** read in a named source; **[A]** assumption, not
checked in the code.

**Numbering.** The 25 Nov entry (line 605) called the port round trip "layer 1" and pure `extern` "layer 2". This note follows the
user's current wording: **layer 1 = pure C functions, layer 2 = effectful C calls through Task/Cmd.** The port round trip is E3 itself.

The user's fixed position (effects through Task/Cmd, no real threads, C only, GMP first) is taken as given.

---

## 1. Layer 1: pure `extern` functions

### FFI-D1. Syntax

**Recommend:** a top level declaration in `.fmn` modules only:

```elm
extern "fmn_fx_add" addI : Int -> Int -> Int
extern "cbrt" cbrt : Float -> Float
```

`extern` is a **contextual** keyword: only at column 1 followed by a string literal (or by `type`, D5). Neither form is valid Elm, so
no `.elm` program and no identifier named `extern` changes meaning. The declaration defines an ordinary exposable value; used first
class or partially applied, the compiler wraps it in a closure like any top level function. Zero argument externs are refused (no
constants from C in Phase 1). An `extern` in a `.elm` module gets `FICCUS ONLY` like the T1a O6 import check [S].

Alternatives: (a) Haskell's `foreign import ccall "sym" name : T`: same content, more words. (b) A pragma on a bodiless
annotation: invisible to tools that ignore pragmas. (c) C symbol = Ficcus name: renames become ABI changes.

### FFI-D2. Type mapping and the C ABI

**Recommend: the compiler emits the C prototype from the Ficcus type; the generated C file includes no user header.** A scalar only
extern may name a library function directly when its real prototype is exactly the mapped one (`cbrt`); anything else goes through a
**shim** the binding author writes against `fmn_ffi.h`. This keeps the generated C text independent of system headers.

| Ficcus | argument | result |
|---|---|---|
| `Int`, `Int8`..`Int64`, `Word8`..`Word64` | `int64_t`, `int8_t`..`uint64_t` (natural width; the 8 byte slot is narrowed by the call site) | same; widened on return |
| `Float`, `Float32` | `double`, `float` | same |
| `Bool` | `int` (0/1) | `int`, any non zero is `True` |
| `Char` | `uint32_t` code point | `uint32_t`, invalid scalar → U+FFFD |
| `String` | `const char *p, size_t n` (two arguments, UTF-8, borrowed) | `fmn_str` built by `fmn_ffi_string(p, n)` (copies, validates) |
| `Vector T`, T fixed width | `const T *data, size_t len` (borrowed view) | built by `fmn_ffi_vector_alloc(elem, n, &data)` |
| handle type (D5) | `void *` to the payload (borrowed) | built by `fmn_ffi_handle_new(&cls, &payload)` |
| `( a, b )`, `( a, b, c )` | refused | `void` return, out pointers appended: `T1 *o1, T2 *o2` |
| `Maybe a` | refused | `int` return (0 = `Just`), out pointer for `a` |

Pointer plus length, not a struct by value: no struct ABI question between tcc and a gcc built shim. **Refused** with a message naming handles or ports: records, `List`, `Array`, `Dict`, custom types, functions,
`Json.Value`, `Maybe` arguments, nested tuples, `()`. Records are refused because their C layout would be a second ABI (FFI-D10).

**As built (FFI-b):** a narrow result is not built in a separate buffer: `fmn_ffi_vector_alloc` makes the Vector itself (8 bytes per element) and the shim writes natural width elements at its start; the generated code's `fmn_ffi_vector_finish` widens in place from the last element down and checks the kind and a single return (runtime/fmn_ffi_vec.h). Arguments are staged per call as below. The C texts are in Firmiana.Mono.FfiMap (element kinds from E3's PortFmn.rawElem; the narrow/widen loops are twins of runtime/fmn_ports_fmn.h's, which only programs with ports contain). `enum fmn_el` is declared by both runtime/fmn_ffi.h and runtime/fmn_ports_api.h under one guard (`FMN_EL_DEFINED`), so a shim may include them in either order.

**As built (IO-d):** the `Bytes` row (elm/bytes): argument `const uint8_t *data, size_t len`, a borrowed view of the Bytes value
itself (a raw vector of 1 byte elements, no copy); result `fmn_ffi_bytes_t` built by `fmn_ffi_bytes(p, n)` (copies). It is a scalar
like `String` for pure externs and extern tasks (`FBytes` in Firmiana.Mono.Extern; runtime/fmn_ffi_bytes.h, emitted with user externs and
with FileSystem's shims).

**Vectors of narrow elements before G30 (as E3 D10):** a `Vector Word8` argument is narrowed into a staging buffer per call, freed
after it; a result is built in a staging buffer and widened by `fmn_ffi_vector_finish`. The API does not change when G30 lands; then
both become zero copy. Strings validate on the way in (decision rev 134 (8)).

Alternatives: (a) include the user's header, emit no prototype (checked match, but the generated file depends on include paths and
tcc must parse every library header); (b) C's own types (`long`, `size_t`): needs platform sized types, left out in rev 132.

### FFI-D3. Ownership under reference counting

**Recommend: every argument is borrowed for the duration of the call; every result is owned (count 1).**

- C must not keep or write argument data (views are `const`); no `retain` in layer 1. The Rc pass treats extern parameters as borrowed, which avoids a dup/drop pair per argument [A: that the Rc
  pass's borrowed parameter convention (rule 2 `Borrow`) can be applied to an extern call site unchanged; checked in FFI-a].
- Results are built only through the `fmn_ffi_*` constructors, which return unique objects, so a result vector or handle can be
  written in place by the next Ficcus operation (Perceus reuse as usual).
- In place (`owned`) arguments: FFI-D11.

Alternative: consumed arguments (C releases): a missed release is a leak invisible to `--rc`.

### FFI-D4. The purity promise

**Recommend:** `extern` promises that the result depends only on the arguments (handle payloads included), the call has no
observable effect, is deterministic and terminates. The compiler may therefore drop a call whose result is unused, share equal calls
(CSE), reorder, hoist out of loops and duplicate a call into specializations. It never evaluates C at compile time. A broken promise
is undefined behaviour at the language level (as `unsafePerformIO`); the docs say so, the compiler cannot check it.

Consequence for handles: a pure extern must not modify an argument handle's payload, so GMP shims allocate the result
(`mpz_init(r); mpz_add(r, a, b)`). That costs one allocation per operation; FFI-f can remove it for unique arguments.

**Errors:** a pure extern cannot throw. Expected failure is `Maybe a` (D2). An impossible state calls `fmn_ffi_crash(msg)`, which ends
the program as `Debug.todo` does (stdout flushed, message, exit 1). Out of range values cannot arrive: arguments are in range by type,
results are exact C types, strings and chars are repaired to U+FFFD, `Bool` is normalised. A C crash or UB is the shim's bug; the
sanitizer gate (FFI-D12) is the defence.

Alternatives: (a) `Result String a` results (heavier ABI; the binding can map `Maybe` to `Result`); (b) every extern a Task (GMP
arithmetic unusable).

---

## 2. Opaque handles with destructors

### FFI-D5. `extern type` and the handle class

**Recommend:**

```elm
extern type Mpz = "fmn_gmp_mpz"        -- C defines: const fmn_handle_class fmn_gmp_mpz;
```

```c
typedef struct fmn_handle_class {
    const char *name;
    size_t size;                                    /* payload size, stored inline after the header */
    void (*finalize)(void *payload);                /* required */
    void (*copy)(void *dst, const void *src);       /* optional: needed by FFI-f `owned` arguments */
    int  (*equal)(const void *a, const void *b);    /* optional: needed by == */
    int  (*compare)(const void *a, const void *b);  /* optional: a `compare` member */
} fmn_handle_class;
```

- A handle type has no constructors; values come only from externs. It is an ordinary opaque type for the module system, so A3
  `where` members (written in Ficcus over externs) attach to it and `+` works on a GMP `BigInt` (decision rev 425).
- **Object:** the standard header (`nptr` 0), a pointer to the class, then the payload inline (`mpz_t` is 16 bytes [A]); one
  allocation, no second `malloc`. [A: whether `cls` can mark "handle" so the drop path calls `finalize`; read `fmn_rt.h` in FFI-c.]
- **Finalizer** runs synchronously when the count reaches zero, on the loop thread. It must not allocate Ficcus values, call
  externs or touch the scheduler; it may call `free`, `mpz_clear`, `close`. Teardown (`FMN_DROP_ALL`) runs the finalizers of
  everything still reachable; under `--rc` handles are counted in `live` like any object.
- `==` calls `equal`; without it, a runtime crash with Elm's wording for functions (`Trying to use (==) on ...`), because pointer
  identity would let CSE change results. `Debug.toString` gives `<internals>` (as T1a O7 [S]). Handles are refused in port payloads.
- No `nptr`: a handle cannot reference Ficcus values, so no cycles through C.

**GMP as the first customer:** a Ficcus native package `gmp` (binding) and a second BigInt core package with the `cmditch/elm-bigint`
API over `Mpz`, chosen by the package substitution table (rev 493) when the application asks for it; the pure Ficcus BigInt stays the
oracle, the fallback and the JS path (rev 418 (3)). LGPL: dynamic link only.

Alternatives: (a) a `void *` payload malloc'd by C (two allocations; kept as `size 0`); (b) deferred finalisers (only with threads);
(c) `==` as identity.

---

## 3. Layer 2: effectful C calls

### FFI-D6. Effectful externs are Tasks

**Recommend:**

```elm
extern task "fmn_fs_read" readFile : String -> Task Int (Vector Word8)
```

- Arguments and results use D2's table; the error type is a mapped type too (`Int` code or `String`); the binding maps it to a custom
  error with `Task.mapError`. A `Cmd` comes from `Task.attempt`/`perform`: the Task manager is the manager (E2), the result reaches
  `update` as every task result does (EFFECTS-DESIGN 1.5 [S]). No new manager and no new effect concept, as EFFECTS-DESIGN 3.6 says.
- **No purity promise**: the call happens when the task runs, once per run, in program order on the process.
- **ABI, two forms chosen by the shim's return:**

```c
/* synchronous: finishes now */
int fmn_fs_read(const char *p, size_t n, fmn_vec *ok, int64_t *err);     /* 0 = succeed, 1 = fail */
/* asynchronous: returns FMN_FFI_PENDING after keeping the pending token */
int fmn_fs_read(const char *p, size_t n, fmn_ffi_pending *pt);
void fmn_ffi_succeed(fmn_ffi_pending pt, ...);  void fmn_ffi_fail(fmn_ffi_pending pt, ...);   /* loop thread only */
```

  The asynchronous form is the runtime's binding (`start` + `resume` + cancel, EFFECTS-DESIGN 3.6 [S]) with the boxing hidden. `extern
  task` binds the synchronous form, `extern task async` the asynchronous one (which may still finish at once).
- **Kill** of the waiting process calls the extern's optional `cancel(pending)`; a completion that arrives after the kill is ignored
  by an epoch, as T1a's stale `receiveWithin` timer [S].
- **Blocking:** a synchronous call blocks the single scheduler thread: all processes, `Concurrent` included, and timers (they fire
  late, in order). Accepted in Phase 1 and documented.
- **Workers (T1c-4, decided).** In a program with worker threads the user's synchronous `extern task` runs on the main loop thread: a
  worker hands the call over, its process waits, the result comes back as a message, and the other processes of that worker go on. So the
  C need not be thread safe. A call that has not started when its process is killed is not made (one atomic claim per call; the start
  of an asynchronous task too). The runtime's own tasks (files, console)
  and pure externs run on the worker: **the C behind a pure `extern` must be thread safe.** There is no mark for a thread safe
  `extern task` yet. Programs with one thread do not change. Details: docs/notes/T1C-4.md section 1.
  `Cli.exit` on a worker waits for a call that runs on the loop thread, however long: the limit of 100 ms covers workers only. So C
  that blocks for seconds delays the end by as much, and C that waits for something only a worker gives may never return.
- **Long work:** the shim starts its own thread, copies the borrowed arguments before returning `PENDING`, and completes through E3's thread safe post [A: the D14 function set, not read here], whose callback runs on the loop
  thread and calls `fmn_ffi_succeed`. No Ficcus value is touched off the loop thread, so non atomic counts stay sound (T1-D8/D9 not
  needed). This is the user's "host's own threads through the E3 API".
- **`Concurrent`:** spawning an extern task gives concurrent waiting, not computing (its C runs on the loop thread, with workers too).

**As built (FFI-e2):** `extern task async "sym" f : A -> Task E V`, native C only (`--target=wasm` refuses it: the reactor's token path
is answered by JavaScript, WASI has no threads). Shim `int sym(args, V *ok, E *err, fmn_ffi_pending pt)`: 0/1 finish at once, `FMN_FFI_PENDING`
keeps `pt`. Completion from any thread by class (`fmn_ffi_succeed`, `_int`, `_float`, `_string`, `_bytes`, `fmn_ffi_fail_*`): it copies the
result and posts it (`fmn_post`, a mutex FIFO plus a self pipe; the loop polls it with the next deadline); the loop applies it at the top
of a later turn. `fmn_ffi_on_cancel(pt, fn, env)` runs once on kill or teardown. Tokens: generation << 32 | slot; stale completions
counted, a second one refused in debug builds. The scheduler hooks are text patches (Firmiana.Mono.ExternAsync), so other programs' C is
unchanged. E3e should build on `fmn_post`.

**As built (FFI-hold, 1 Dec):** `void fmn_ffi_no_hold(fmn_ffi_pending pt)`, from the start call or any host thread: the token's thread waits
on the program (a timer, a message), so under `FMN_TIME` the token does not hold the virtual clock (`fmn_loop_holds`; it is marked as the
stdin tokens are, `onfd`). From the loop thread it applies at once, from another thread it is posted (`fmn_post`). Harmless twice, after the
completion or kill, for a stale token; without `FMN_TIME` it does nothing (the token keeps the loop alive as before). Only the
declaration is the shim's: a thread that waits on something the program never provides still stalls the program. Cases `ffihold-*`
(`ffihold-stall` proves the stall without the call). The text of programs without an asynchronous extern task is unchanged.

Alternatives: (a) externs as `Cmd msg` (a Cmd home per extern needs effect modules, kernel packages only [S T1a 8]); (b) a generic
`Ffi` manager with a request table (no gain over the Task manager); (c) a pool thread per blocking call (excluded).

### FFI-D7. Callbacks from C into Ficcus

**Recommend: no Ficcus closures passed to C in Phase 1** (function types are refused, D2). C reaches Ficcus only by (1) completing a
pending task, (2) `fmn_port_send` to an incoming port (E3, D12's rules), from outside any drain or from a post. **A synchronous extern
(layer 1 or `task`) must not call `fmn_port_send`, `fmn_run` or any scheduler entry**: it runs inside a process step, and a nested
`update` there would replace the model under a running task. Debug builds check a "in extern" flag and crash with a message; release
builds do not check. Subscriptions to C event sources use an incoming port (or later a `Concurrent.Channel` with a host send
function).

Alternatives: (a) pure callbacks (a `qsort` comparator as a borrowed closure): sound and useful, Phase 2 (a trampoline per type).
(b) Re-entrant port sends from synchronous externs: E3 D12's argument covers only manager callbacks.

**Known deviation (R2 review #8, 2 Dec 2026): posted work at the program's end.** `fmn_ffia_teardown` drains the post queue
(`fmn_loop_drain`, `runtime/fmn_ffi_async.h`, `runtime/fmn_loop.h`) inside `fmn_platform_teardown`. A function a shim posted with
`fmn_post` therefore runs during teardown, after `Cli.exit`: if it sends to a port (E3 D14 allows that in a post) it runs Firmiana
updates then, and IO's `fmn_io_code` stops their steps partway, so that batch is processed only in part. A host thread that posts
after this drain leaks its item, which never runs. Accepted; `runtime/fmn_ffi.h` states it for shim authors.

**Restart in one process (T1c-4 review, 12 Dec 2026).** A native .gui can stop and start its program again (a reload) while threads of the
user's C live on.
- *Tokens*: the generations go on over the teardown, so a token of an earlier run never matches; its completion is ignored and counted.
- *Posts* (known limit): the queue of `fmn_post` does not belong to a run. An item posted before the stop can run in the next run, or in
  the teardown's drain when the program has asynchronous extern tasks. The shim must be ready for that; `runtime/fmn_ffi.h` says how.

**R2 review #4 (2 Dec 2026): the builders are the program's thread's.** `fmn_ffi_string`, `fmn_ffi_vector_alloc`, `fmn_ffi_bytes`
and `fmn_ffi_on_cancel` use the non-atomic allocator; a host thread passes values through the completion functions, which copy. In a
program with asynchronous extern tasks a debug build ends with a message when another thread calls a builder
(`Firmiana.Mono.FfiBuilderCheck`); `runtime/fmn_ffi.h` states the contract.

---

## 4. Supplying and linking C

### FFI-D8. `ficcus.json`, packages, compilers

**Recommend:**

```json
"c-ffi": { "sources": ["c/gmp_shim.c"], "include-dirs": ["c"], "pkg-config": ["gmp"],
           "libraries": [], "cflags": [], "ldflags": [] }
```

- In the application's `ficcus.json` and in Ficcus native packages (decision rev 707 item 3). Elm registry packages cannot carry C.
- **Opt in:** an application must list every package that carries C (`"c-packages": ["author/gmp"]`); a dependency that adds C
  without being listed is a build error. Native code then never arrives silently with an update.
- The compiler collects the settings of the dependency closure into `<out>.ffi.json` next to the generated C (sources with content
  hashes, flags, the `pkg-config` output it resolved). The existing compile step (`run_all.py --ficcus-cmd`, a Makefile) passes them on;
  a `--cc` convenience that runs the C compiler itself can come later [A: today the compiler writes C and does not run cc].
- **Generated C**: the extern prototypes only; for a program without externs the text is byte identical to today's (gate).
- **Compilers:** shims have their own flags and compiler (SysV ABI, no structs cross). tcc builds generated C plus shims and links shared libraries (libgmp) [A: trial in FFI-a].
- **Reproducibility:** package C is in the hashed archive; system library versions are recorded in `<out>.ffi.json`.
- **Symbols:** package shims use an `author_pkg_` prefix (warned when missing).

Alternative: link settings in the source (`extern link "gmp"`): defeats the opt in list.

---

## 5. The JS backend

### FFI-D9. Refusal

**Recommend:** a JS build that **reaches** an `extern`, `extern task` or `extern type` from `main` fails with `C FFI NOT AVAILABLE`:
"`Gmp.add` is an `extern` (a C function). The JavaScript backend has no C FFI. Use the C backend, or a package without externs
(the pure `BigInt` core package has the same API)." Unreached externs in a package are allowed, so one package can serve both.

Alternatives: (a) refuse any module with an extern (no mixed packages); (b) a Ficcus fallback body for JS (substitution already
covers BigInt; later).

---

## 6. Relation to E3's typed structs per port

### FFI-D10. No typed structs now

**Recommend:** E3 D1 left typed C structs per port to this note. **Do not add them in F1.** Records are refused in externs as well,
so Phase 1 has no generated struct ABI. The shared part is the **mapping module** (Int and sized ints, `Float32`, vector views,
staging buffers, string validation): one CGen module used by externs and by E3's raw vector path. Typed structs return only if E3's
throughput benchmark (E3 D16) shows the tree costs more than about 2x for flat record ports and a user needs that rate.

---

## 7. Tests and gates

### FFI-D11. In place arguments (deferred, measured)

**Recommend deciding after FFI-d's measurement:** an `owned` marker on a handle or vector argument (`extern "f" f : owned Mpz -> Mpz
-> Mpz`) makes the call site pass a unique object (copy hook when shared; a class without `copy` cannot be `owned`); C may write it
and must return it as the result. This is Perceus reuse across the boundary and removes the allocation per GMP operation.

### FFI-D12. Fixture, oracles, gates

**Recommend:**

- **Fixture** `ficcus-tests/ffi/fixture/` (one C file, no dependencies): each mapped type at its boundaries (NaN, -0.0, `Float32`),
  invalid UTF-8, empty strings and vectors, the `Word8` staging path, tuple and `Maybe` results, a handle class with `fixture_live()`
  0 at exit, `equal` absent, sync/async tasks, host thread completion, cancel on kill, the re-entrancy crash, and every refusal.
- **Oracles:** expected outputs are hand reasoned for the fixture (no Elm reference exists); for GMP, **differential** against the pure
  Ficcus BigInt (same API, fuzzed operation sequences) and `cmditch/elm-bigint` under node.
- **Gates per slice:** ASan+UBSan on generated C and shims; `FMN_DROP_ALL`; `--rc` live 0; a tcc build; a3b identity (C text of
  every program without externs unchanged); JS identity 28; suite 16/16; attach, types, effects e1-e3, t1a as now; rcfuzz settings
  over the FFI cases.

---

## 8. Slices

All slices Sonnet.

| Slice | Content | Size (Haskell / C / tests) | Opus review |
|---|---|---|---|
| FFI-a | D1 parsing, D2 scalars and strings, D3 borrowed call sites, D9 refusal, D8 manifest, fixture, tcc trial | 700 / 150 / 40 cases | short (Rc treatment of call sites) |
| FFI-b | vectors (views, staging), tuple and `Maybe` results | 350 / 120 / 25 | no (in FFI-c's) |
| FFI-c | D5 handles: class, inline payload, finalize on drop, teardown, `==`, `toString`, `live` | 450 / 200 / 30 | **yes** (RC soundness) |
| FFI-d | GMP binding package, BigInt on GMP, substitution, piDigits, measurement | 50 / 250 + 600 `.fmn` / differential fuzz | no |
| FFI-e | D6/D7 `extern task` sync and async, cancel, host thread completion, debug check | 500 / 250 / 25 | **yes** (scheduler, re-entrancy) |
| FFI-f | D11 `owned` arguments, if FFI-d shows the allocation matters | 300 / 50 / 20 | **yes** (uniqueness) |

FFI-e needs E3's thread safe post only for host thread completion.

---

## 9. What needs a measurement or trial

1. **piDigits** (n = 10,000) against the C GMP program: decides FFI-f.
2. **tcc** linking `libgmp.so` beside a gcc built shim (FFI-a).
3. **Rc**: does the borrowed parameter convention fit extern call sites unchanged (FFI-a).
4. **Header**: can `cls` mark a handle without slowing ordinary drops (FFI-c).
5. **Staging cost** of a 1 MB `Word8` vector per call before G30 (FFI-b). **Measured (FFI-b, 2026-11-30, native gcc -O2, --rc, 2000 calls, best of 5):** a `Vector Word8` argument of 1 M elements costs about 220 us per call more than a `Vector Int` view of the same length (narrowing 8 MB into a malloc'd 1 MB buffer); a `Vector Word8` result about 160 us more than a `Vector Int` result (in place widening). Both are memory bound and vanish with G30.
6. **Call overhead** against an inlined kernel (`cbrt` in a loop).

---

## 10. Proposed shared file entries (not applied)

Decisions: "PROPOSED (27 Nov, `docs/FFI-DESIGN.md`) FFI-D1 to D12; layers renumbered against rev 605." Checklist: FFI-a to FFI-f.

## 11. Decisions for the user, in recommendation order

1. FFI-D3 borrowed arguments, owned results. 2. FFI-D4 purity promise; `Maybe` for failure. 3. FFI-D2 mapping table, emitted
prototypes, shims. 4. FFI-D5 `extern type` handles, GMP first. 5. FFI-D6 `extern task` (sync/async), blocking accepted.
6. FFI-D7 no closures to C, no re-entry. 7. FFI-D1 syntax. 8. FFI-D8 `c-ffi`, opt in list, manifest. 9. FFI-D9 JS refusal of
reached externs. 10. FFI-D10 no typed port structs. 11. FFI-D12 gates and slices FFI-a to e. 12. FFI-D11 after piDigits.
