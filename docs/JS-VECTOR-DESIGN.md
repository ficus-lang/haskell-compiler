# JS-c: `Vector` on the JavaScript output (design note)

30 Nov 2026, branch design/js-c from ficus ddb3f73c. Read: docs/JS-FEATURES-DESIGN.md (sections 2, 3), runtime/fmn_sized.js,
overlay/Vector.elm, runtime/fmn_vector.h, `Firmiana.JsOverlay`, the header of `Firmiana.JsElab`, `CGen` (Vector show/eq/cmp),
docs/E3-PORTS-DESIGN.md D9. Tags: **[src]** read, **[run]** measured here (node v21.5.0, `firmiana-tools/jsvec/`), **[asm]** assumed.

## 0. Summary

`Vector` has no `JsOverlay` row today: no JS kernels at all **[src]**. JS-c adds `runtime/fmn_vector.js`. A Vector is a
**handle**: the newest version holds the buffer (typed array or Array), an older one a link to a newer handle plus one undo
entry. **Per element kind kernels**, emitted as separate source text, are picked by elaboration. Prototype **[run]**:

| case | hand JS | version array | ratio |
|---|---|---|---|
| read 2e7 `Float64Array` through `get` (one kind per kernel) | 13.4 ms | 13.7 ms | 1.02x |
| same, kernel shared by three buffer kinds | 13.3 ms | 85.0 ms | 6.4x |
| same, closures from one factory (shared V8 feedback) | 13.4 ms | 39.1 ms | 2.9x |
| sieve 5e6, `set` per store, `Uint8Array` | 14.1 ms | 99 ms | 7.0x |
| sieve 5e6, plain Array buffer | 16.3 ms | 152 ms | 9.4x |
| push 1e6 Float (hand: `Array.push`), `Float64Array` | 15.6 ms | 8.5 ms | 0.55x |
| set loop 2e4: copy on update (`slice`) vs version array | 34.6 ms | 0.10 ms | copy is 332x slower |
| reroot, per undo step (distance 10, 100, 1000) | | 7.3, 7.6, 8.6 ns | |

An update costs one small allocation (the new handle) plus the undo store, about 7 ns. Reads cost nothing extra once a
kernel sees one buffer kind, hence per kind kernels, and not from a factory.

## 1. Representation

**Handle** (`_FmnVec`, one class, one shape): `k` the kind, `a` the buffer or `null`, `n` this version's length, `p` the next
newer handle, `i`/`x` the undo entry (the index and the old value; for a block entry, `i` the start and `x` an array of old
slots), `w` the reroot budget (section 2; meaningful on the root only).

- **Root:** `a !== null`; `a.length` is the capacity, `n <= a.length`. Exactly one root per buffer.
- **Other version:** `a === null`. Its content is its root's content with the undo entries along the path `h, h.p, ..` applied
  newest first, cut to `h.n`. Every handle keeps its own length, so `push` is just a store at index `n` plus a length change.
  The undo entry saves the old slot `a[n]`, which an older, longer version of the family may still need.
- Pointers run from old to new only, so an unreachable old version and its undo entry are garbage: the log never outgrows
  the reachable versions.

**Kinds** (one object each: `mk(cap)`, the element printer, the port tag):

| element type | kind | buffer |
|---|---|---|
| `Int`, `Int64`, `Float`, `Float64` | `f64` | `Float64Array` (`Int` is a double on JS; exact) |
| `Float32` | `f32` | `Float32Array` |
| `Int8`, `Int16`, `Int32` | `i8`, `i16`, `i32` | `Int8Array`, `Int16Array`, `Int32Array` |
| `Word8`, `Word16`, `Word32` | `u8`, `u16`, `u32` | `Uint8Array` (never `Uint8ClampedArray`), `Uint16Array`, `Uint32Array` |
| `Word64` | `u64` | `BigUint64Array` |
| everything else (`Bool`, `Char`, `String`, records, tuples, custom types, functions, Vectors), and unknown | `any` | `Array` |

**Choosing the kind (elaboration, `Firmiana.JsElab`).** A rule 1 analogue, with a new head kind for the overlay functions of
`Vector`. Where the instance type of `a` is known (the recorder gives it), `Vector.get` becomes the per kind copy
`_FmnVec_u8_get`, and so on. The building functions (`empty`, `withCapacity`,
`singleton`, `repeat`, `initialize`, `fromList`) and the result side of `map`/`indexedMap` get the kind of their result
type. `sortPerm`/`sortIdx` always give `f64`.

**Unknown element type** (a use at a type variable of polymorphic code): the `any` kernels, which read `v.k` and work on any
buffer. They are correct but megamorphic. A building function at an unknown type makes an `any` vector. So one `Vector Word8`
may be typed in one place and plain in another. That is sound because every value is stored normalized (section 4), and
equality, printing and ports see only the content (section 3). A `u8` kernel can receive a plain Array built by a
polymorphic helper, so each per kind kernel tests `v.k === K` once per call and falls back to the `any` path.
**Recommendation:** kind in the object plus `any` fallback now. Dictionary passing of the kind (rule 2, a hidden parameter
per polymorphic function over `Vector a`) later, only if the gate shows a polymorphic hot path (Q1).

**Emission:** `fmn_vector.js` is a template with `$K` placeholders. The generator instantiates it once per kind the program
uses: separate source text, separate V8 feedback (the 2.9x row). Unreached kernels are dropped.

## 2. Operations

| operation | newest version (root) | old version |
|---|---|---|
| `length`, `isEmpty` | O(1) | O(1) (own `n`) |
| `get` | O(1) | reroot, O(d) |
| `set`, `swap`, `update` | O(1): store, new root handle, old handle gets the undo entry | reroot, then O(1) |
| `push` | O(1) amortized: room means store + undo; full means a fresh buffer of twice the capacity, a new independent family | reroot, then the same |
| `append a b` | O(len b): in place when `a` is the root with room (one block undo entry); else a fresh buffer | reroot `a` |
| `slice` | O(len) copy, always (a shared `subarray` would see later in place stores) | reroot, then copy |
| `map`, `indexedMap`, `filter`, `initialize`, `repeat`, `fromList` | O(n) into a fresh buffer, no handle per element | reroot once |
| `foldl`, `foldr`, `toList`, `toIndexedList` | O(n) | reroot once |
| `sort`, `sortBy`, `sortWith`, `sortPerm` | O(n log n) on a fresh copy, the merge order of `fmn_sort.h` (Powersort, stable, L15) | reroot once |

`d` is the number of updates between the version read and the root. `Array` conversion goes through `List` (the overlay
has no `Array` functions) **[src]**.

**Rerooting** (iterative, so no recursion depth): collect the path from `h` to the root `r`. Then, from the root end, for each
step `c` (where `c.p === r`): swap `a[c.i]` with `c.x`, turn `r` into a child of `c` holding the inverse entry, and move the
buffer to `c`. A block entry swaps a range. The cost is about 8 ns per step **[run]**. The handle count does not change.

**Budget and flattening.** Alternating reads of two versions far apart would cost O(d) every time. The root carries a budget
`w`, initially `max(64, n)`, which moves with the buffer. A reroot of distance `d` spends `d`. When `d > w`, the kernel
**flattens** instead of rerooting: it copies the root's buffer (O(n)), applies the path's entries to the copy (O(d)), and
makes `h` the root of a new family with a full budget; the old family is untouched. Reroot work between two copies is then
at most about `n`, O(1) amortized per element copied. Undo log memory needs no limit (section 1).

## 3. Soundness

Elm's `_Utils_eq` walks object keys and `_Debug_toAnsiString` prints objects as records **[asm: Elm kernel]**, which would
expose `a`, `p`, `w`. `fmn_vector.js` wraps both, as `fmn_sized.js` wraps the printer for `bigint` **[src]**:

- **`==`:** two handles are equal when their lengths are equal and their elements are equal element by element (reroot both
  first). Typed kinds compare with `===`: NaN is unequal, `-0 == 0`, as Elm does on numbers. `any` compares with Elm's
  `_Utils_eqHelp`. This matches C's `vectorEq` (length, then the elements) **[src]**. JS-d's `eqFn` (scope 5) and
  `compareFn` (scope 2) gain a `Vector` case: element member `eq`/`compare`, then lexicographic order with length last, as
  C's `vectorCmp` does **[src]**.
- **`Debug.toString`:** `Vector.fromList [` + elements joined by `,` + `]`, as C prints them **[src: CGen showStmt]**. The
  element printer comes from the kind: `f32` uses `_FmnSized_f32ToString`, so a `Vector Float32` prints like C even though
  a scalar `Float32` keeps the KNOWN difference of JS-a. `u64` prints decimal. The rest use Elm's printer.
- **Closures holding old versions, a version reached from two places:** a handle *is* the value. No operation changes a
  handle's content, only where the buffer is; a closure holding an old handle reads it later through a reroot.
- **Callbacks** (`map`, `fold`, `filter`, `update`, comparators) may touch any version of the same family and reroot the
  buffer under a running loop, so a kernel re-tests `v.a === null` after each callback (one load, as `get`).
- **Exceptions mid-update** (stack overflow, `Debug.todo`, a throwing comparator): an update first computes all that can call
  Elm code (`f x` for `update`; sort works on its own copy), then allocates the new handle, then only stores. A throw leaves
  every handle's content unchanged; rerooting makes no calls.

**Invariants a reviewer should check:**
1. Exactly one root per buffer. Every chain of `p` links ends at the root of the same buffer. `n <= a.length` on the root.
2. Content(h) is fixed for the handle's lifetime: every kernel leaves the content of every reachable handle unchanged.
3. No kernel holds a buffer across a call into Elm code.
4. An update runs: compute, allocate, then stores only. No throwing call after the first store.
5. Every stored element is normalized for its type (section 4). In an `any` buffer, the scalar invariant of `fmn_sized.js`
   holds.
6. `==`, `compare`, `Debug.toString`, ports and Json see only the content: never the kind, the capacity, the chain or the
   budget. In particular an `any` and a `u8` vector with the same elements are equal and print alike, except for `Float32`
   elements in an `any` vector, which print as doubles (KNOWN, as the scalar).
7. An Elm-only program never reaches `fmn_vector.js`: the redirect is guarded by the marker `FmnVectorBuiltin`, as in
   JS-a.

## 4. Sized element semantics

Scalars are already normalized on JS (`fmn_sized.js`: sign extended IntN, zero extended WordN, `Math.fround` Float32, BigInt
Word64) **[src]**. A typed array store converts again: `ToInt8` .. `ToUint32` wrap modulo 2^w, `Float32Array` rounds as
`Math.fround`, `BigUint64Array` applies `BigInt.asUintN(64, ..)`. On normalized values these are the identity, so typed and
`any` buffers hold the same element, and a missed normalization is still caught. Two cases need care:
- `BigUint64Array` throws a TypeError on a Number. Word64 values are always BigInt (JS-b) **[src]**, and the port decoder
  must keep that.
- `Int64` and `Int` in a `Float64Array` are exact doubles, exact only within 2^53 as everywhere on JS (JS-b line).
  `Float64Array` keeps `-0` and NaN, and NaN payloads cannot be seen.

`Bool` and `Char` stay `any` (Q4): a `Uint8Array` of Bools would need a conversion on every read.

## 5. Ports and Json

- **Outgoing:** the generated encoder knows the exact port type. A numeric `Vector` anywhere in the payload (field, list
  element, nested) becomes a **new** typed array of the type's kind, filled from the content: `slice(0, n)` when the buffer
  is already that kind, else a loop. `Vector Int`/`Float` give `Float64Array`, `Word64` gives `BigUint64Array`.
  Non-numeric Vectors give plain Arrays of encoded elements, which matches E3 D9 on C (only raw kinds cross as raw)
  **[src]**.
- **Incoming:** the decoder accepts a typed array or a plain Array. It always copies, because the host keeps its buffer.
  Each element is checked by the scalar decoder rule of its type: an integer in range for IntN/WordN, a BigInt or a safe
  integer for Word64 (the JS-b rule), any number for Float/Float32 (rounded). A failure is an ordinary decode error, as for a
  List. Fast path: a typed array of exactly the kind gives `slice()` with no checks.
- **`Json.Encode` of a Vector:** the API has no Vector encoder. `Json.Encode.list f (Vector.toList v)` works and gives a
  plain array. JS-c adds none (Q6 offers `Vector.encode`).
- **A typed array inside an incoming `Json.Value`:** Elm's `_Json_isArray` rejects it (`Decode.list` fails); C converts it
  (D9). Recommendation: keep Elm's decoder (Elm-only identity), document it (Q5).

**As built (JS-c3, 30 Nov 2026).** `Firmiana.JsPorts` (called by `Optimize.Port`) and the chunk `runtime/fmn_ports_fmn.js`, emitted once and
only when a port reaches it, so a program without such a port is generated as before. A `.fmn` module built to JavaScript now
accepts every Firmiana payload type, the same set as C (`Canonicalize.FmnPayload`). The decoders are Elm `PRIM` decoders (a function
from the raw value to a Result), so a failing element gives Elm's own `Index i (Failure ..)`, exactly the error a List decoder
builds. A value that is neither an Array nor a typed array gives C's text (`runtime/fmn_ports.h` `fmn_pd_explain`): `Expecting a raw
vector of <ELEMENT> elements or an ARRAY` for a numeric Vector (INT, FLOAT, INT8 .. WORD64, FLOAT32), and `Expecting an ARRAY` for
any other. WASM passes a non-array to C, so it gives the same text. The scalar texts are C's
(`runtime/fmn_ports_fmn.h`): `an INT8 (a whole number from -128 to 127)` and so on, `a WORD64 (...)`, and `a FLOAT` for Float32.
Word64, as a scalar and as an element, takes a BigInt from 0 to 2^64 - 1 or a whole Number from 0 to 2^53. A typed array of
exactly the kind is sliced without checks, except for `Vector Int`: Int and Float share `Float64Array`, so a `Vector Int` checks
each element as Elm's Int decoder does (kernel `fmnPortDecode_f64int`), and a 1.5 is refused. The sized scalars
(`Int8` .. `Word32`, `Float32`) are now valid port types on JavaScript: a JSON number out, the range check in. Tests:
`firmiana-tests/jsvec-ports/` (141 cases as data in `cases.json`, `drive.js`, `run.py`; gates.sh step `jsvec-ports`).
- **Q5 as built:** a typed array inside a `Json.Value` is refused by Elm's decoders (`Decode.list` fails with `Expecting a
  LIST`; `Decode.field "0"` reads it, as on Elm). **WASM** converts it as C does (D9), so here the two backends differ by design.
- **Texts against C:** the element errors are equal, and so is the text for a non-array where a Vector is expected, kind by kind.

## 6. Benchmark gate

**Programs** (`firmiana-tests/jsvec-bench/`, each a `.fmn` built to C and to JS, output equal to C, then timed):
1. **sieve:** `Vector Word8`, n = 5e6, prime count. Mostly `set`.
2. **n-body:** 5 bodies, positions and velocities in `Vector Float` (`f64`), 1e6 steps, energy printed. `get`/`set` mix,
   Float printing.
3. **byte buffer:** 1e6 `push` of `Word8`, a `foldl` checksum, chunks re-joined by `slice` + `append`, the length and the
   checksum printed.

**Baselines:** `firmiana-tools/jsvec/baselines/{sieve,nbody,bytes}.js`, the same algorithms by hand on mutable typed arrays,
same output. **Runner:** `firmiana-tools/jsvec/gate.py`: best of 5, ratio = Firmiana JS / baseline.

**Targets** (from the prototype): sieve at most 10x (measured 7x), n-body at most 6x [asm], byte buffer at most 3x (push
0.55x, fold about 1x). A copy on update fallback or a lost per kind kernel would show up as 100x or as 3 to 6x on the
read-heavy programs.

**In gates.sh: timings report only** (noisy under `nq`). The step fails only when the output differs from C or a ratio is
above **twice** its target, which catches a quadratic or megamorphic regression without flaking (Q3).

**Finding of JS-c3: an old version kept every later one alive.** Links run from old to new (section 1), so any reference to an
early version kept every later handle and undo entry reachable, and the memory grew with the number of updates rather than with
the content. JS-c3 measured two ordinary sources of such a reference:
- **Elm's call helpers.** `A2(sieve, 2, v0)` holds `v0` in its frame for the whole tail-recursive loop. The sieve kept about 12M
  handles alive (about 1 GB).
- **V8 on-stack replacement.** The OSR'd loop of n-body keeps the interpreter's registers from the moment of OSR. Plain node ran
  out of heap (160000 steps reached 1.2 GB), though a forced full GC freed it all.

**The family cut (JS-c4, 30 Nov 2026; budget and bound corrected by JS-c5 after the review, docs/JS-VECTOR-REVIEW.md S1, S2).**
Every handle carries `c`, its **derivation budget**: the stores a version derived from it may still take before a cut. A family
starts (a new vector, a flatten, a capacity growth, a cut) with `c0 = max(64, ceil(capacity × element bytes / 64))` (JS-c5; 8
bytes for a slot of an `any` Array, `BYTES_PER_ELEMENT` for a typed array; JS-c4 used `max(64, n)`). A `set`, each `swap` half
and a `push` give the new version `c - 1`; an `append` of `m` elements gives `c - m`. A reroot does not move `c`: every handle
keeps the budget it was created with (JS-c4's `h.c = r.c` after the reroot loop was a no-op, `r === h`, and is deleted). When a
store finds `c` too small (`c < 1`, or `c < m` for an append), it writes into a copy of the buffer, returns a root of a new
family, and leaves the old root as it is: it keeps its buffer, gets no link and no entry. `swap` stores its second element
through the first result's buffer, because a cut gives that result a copy.
- **Every version still reads its own content.** A version's content is its family root's buffer with the entries on its path
  applied (section 1). A cut writes only into the new copy and changes no field of an existing handle, so every old buffer and
  every old entry is unchanged and every old version reads what it read before. The old family stays a valid family: a reroot or
  flatten inside it works as before, and a later update of its root is an ordinary store.
- **The bound (JS-c5).** The versions of a family form a derivation tree rooted at its first version `f` (`c(f) = c0`). A
  version at stores-depth `s` below `f` has `c = c0 - s >= 0`, so every version is at most `c0` stores (and at most `c0`
  handles) below `f`. Links join only parent and child in this tree (a store links parent to child; a reroot reverses links
  along a path but adds no other), and they all lead to the one root, so the links from a held version `v` follow the simple
  tree path from `v` to the root: up to their common ancestor, then down. That path has at most `2·c0` edges: `v` keeps at most
  `2·c0 + 1` handles and undo entries of at most `2·c0` slots (an append counts its `m` slots) alive, plus the root's buffer.
  With `c0 = capacity × bytes / 64` and a handle of about 70 bytes, that is about 2.2 times the buffer's bytes (JS-c4: `2·n`
  handles, about 140 times the buffer for `Word8`). JS-c4 stated `max(64, n) + 1`, which held only before any read: the
  reviewer reached 198 handles with `n = 100` (99 sets, a read of the first version, 99 sets from it). A cut adds no link
  between families; a link into another family comes only from a flatten (section 1: the older handles keep their link to the
  flattened version), and each flatten needs a read of a distant version. The cost is one buffer copy per `c0` stores: about
  64 bytes copied per store, amortized.
- **An exhausted version copies on every update (S1).** A version with `c = 0` (one `c0` stores below its family's first
  version) keeps `c = 0` for good: every update *of that version* copies the whole buffer, O(n), because the old root may not
  get a link. Its descendants are new families with full budgets, so a loop that threads its vector is not affected; a program
  that keeps one exhausted version and updates it many times is (the reviewer's program: `Vector Float` of 1e5 elements, a base
  built by 1e5 sets, then 20,000 one-store updates of that base: 56 ms when the base is one store short of the budget, about 3 s
  under JS-c4 when exactly at it). The byte budget makes such versions occur once every `c0` stores instead of once every `n`.
  jsvec-bench reports this program (`s1`, report only).
- **Tests.** `test_vector.js` section 8: 3000 mixed stores per kind (`any` and the 9 typed kinds) with every version kept. Before
  any read the first version reaches at most `c0 + 1` handles; every version reads its model content; after those reads every
  version reaches at most `2·cmax + 1` (`cmax` the largest family budget of the run). The constructed worst case at 4096
  elements reaches exactly `2·c0 - 1` handles for each kind (127 for `u8`, `c0 = 64`; 1023 for `f64`, `c0 = 512`).

**Measured (JS-c4, node v21.5.0, best of 5, node startup subtracted, plain node; `firmiana-tools/jsvec/gate.py`; the peak heap comes
from `--trace-gc`).**

| program | Firmiana JS | baseline | ratio | target | peak heap |
|---|---|---|---|---|---|
| sieve | 1218 ms | 20 ms | **60x** | 10x | **746 MB** |
| n-body | 2482 ms | 73 ms | **34x** | 6x | **11 MB** |
| bytes | 70 ms | 38 ms | **1.8x** | 3x | **5 MB** |

All three outputs equal C and the baselines; the ratios are report only (Q3 as decided). Before the cut, n-body ran out of heap
on plain node. The sieve is still large: `n` is 5e6, so one family may hold 5M handles of about 70 bytes each, which is far more
than the 5 MB buffer, and `A2` keeps one family alive. A budget in bytes (for example a family of at most `n / 8` stores) would
lower this at the cost of more copies. That choice is left open.

**Measured (JS-c5, the byte budget, node v21.5.0, plain node, gate.py through gates.sh).** Ratios Firmiana JS / baseline (report
only): sieve 16.2x, peak heap 56 MB (JS-c4: 746 MB); n-body 28.4x, 19 MB; bytes 2.5x, 4 MB. All outputs equal C and the
baselines. The S1 line (s1.fmn): exhausted base 1025 ms, one store short 18 ms. The sieve's 60x of JS-c4 was mostly the GC moving
old handles; the budget question above is decided (JS-c5).

## 7. Slices, tests, questions

| slice | content | tests |
|---|---|---|
| **JS-c1** (Sonnet) | `fmn_vector.js`: handle, reroot, flatten, every overlay kernel for kind `any`; `JsOverlay` row (marker `FmnVectorBuiltin`); `==`/`Debug.toString` wraps; sort from `fmn_sort.h` | `firmiana-tools/jsvec/test_vector.js`: random operations against a copying model, old and distant versions (flatten), callbacks updating the same family, a throwing callback; `vector-*` attach cases JS = C; `test_sort.c` vectors |
| **JS-c2** (Sonnet) | per kind kernels: template, elaboration by element type, `v.k` fallback; `Float32`/`Word64` printers; `eqFn`/`compareFn` Vector case | jsc cases per element type, a polymorphic helper feeding a typed use, `Debug.toString`/`==`/derived `compare` equal to C; sized fuzz JS leg over vectors |
| **JS-c3** (Sonnet) | port encoders/decoders, benchmark programs, baselines, `gate.py`, gates.sh step | node port harness (each element type, nested, out of range, BigInt and Number Word64, foreign typed kinds); gate report |
| **review** (Opus) | invariants 1 to 7, Elm-only identity, gate numbers | |

**Questions** (all decided 30 Nov 2026 as the note recommends; each marked **Decided**). The JS backend is for debugging and WASM for production, so the benchmark gate of JS-c3 is report only: it fails on wrong output, never on timings or ratios (this replaces the ratio clause of Q3).
- **Q1 (Decided: the recommendation).** Polymorphic code: `any` kind with the `v.k` fallback (recommended), or pass the kind as a hidden parameter (rule
  2) now?
- **Q2 (Decided: the recommendation).** Reroot budget `max(64, n)` per root, then flatten (recommended), or never flatten?
- **Q3 (Decided: the recommendation).** Gate: timings report only, failing on output and on a ratio above twice the target (recommended), or failing on
  the targets?
- **Q4 (Decided: the recommendation).** `Vector Bool`/`Vector Char` as plain Arrays (recommended), or `Uint8Array`/`Uint32Array` with conversion on read?
- **Q5 (Decided: the recommendation).** Typed array inside an incoming `Json.Value`: keep Elm's rejection and document it (recommended), or patch
  `_Json_isArray` when the Vector marker is present (equal to C)?
- **Q6 (Decided: the recommendation).** Add `Vector.encode : (a -> Value) -> Vector a -> Value` to the overlay on both backends (recommended later, not
  in JS-c), or nothing?
- **Q7 (Decided: the recommendation).** `append` in place with a block undo entry (recommended: a loop of appends stays linear), or always copy (simpler,
  quadratic loops)?
