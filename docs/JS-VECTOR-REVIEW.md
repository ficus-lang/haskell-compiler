# JS Vector review (JS-c1 to JS-c4)

30 Nov 2026, branch review/js-c from ficus 876c35df (JS-c3 and JS-c4 merged). Binary `bin/elmficJC4` (the code of ficus), node v21.5.0.

**Verdict.** No soundness bug found. **Must fix: none.** Three should-fix items and a budget change.


## Findings

### Should fix

**S1. A cut root copies its whole buffer on every later update (JS-c4).** `_FmnVec_store` (fmn_vector.js:104,
fmn_vector_kind.js:45) copies when `v.c <= 0` and leaves `v.c` at 0 for good, so every update of that one version is O(n):

```elm
base = List.foldl (\i v -> Vector.set (modBy 100000 i) 1 v) (Vector.repeat 100000 0) (List.range 1 deep)   -- Vector Float
probe k acc = acc + Maybe.withDefault 0 (Vector.get 0 (Vector.set (k + 1) 5 base))
-- List.foldl probe 0 (List.range 1 20000)
```

deep = 99999: 56 ms. deep = 100000, where `base` is exactly max(64, n) stores deep: 3054 ms. Output equals C. Before JS-c4 both were
O(1) per probe. The cost is part of the cut: the old root may not get a link. Document it in section 6
and add this program to jsvec-bench as a report line.

**S2. `c` does not move with the buffer, and the stated bound is wrong.** In fmn_vector.js:95 `h.c = r.c` runs after the
loop, where `r === h`, so it does nothing. After a reroot, the new root keeps the count it had when it was created. Probe:
take 100 elements, do 99 sets, then read v0. Now `v0.c` is 100 (the comment implies 1). Do 99 more sets from v0, and the
newest version of the first run reaches 198 handles. The note says at most max(64, n) + 1 = 101.
The accident is the better behaviour. `c` acts as a per-version derivation budget: a new version gets `parent.c - 1`. So
every version is at most c0 updates from where its family started, and a held version reaches at most 2·c0 handles (up to
the common ancestor, then down). A true family counter would make *every* version of an exhausted family copy, which is S1
for all of them.
Fix: delete the line. Describe `c` as the derivation budget in the comments and in section 6, and state the bound as
2·max(64, n) handles on a version's path.
test_vector.js section 8 measures reach before any read (lines 153-157), so it cannot see this. Add a case that reads old
versions between the stores. In my probes the longest path was 17 handles with random reads and 198 when constructed.

**S3. No test checks that a typed kernel was chosen.** No file under firmiana-tests or firmiana-tools mentions `fmnVec_`.
If JsVecElab stopped renaming, every output would stay equal (the `any` kernels are correct), every gate green, and
jsvec-bench would only print a ratio. Add a deterministic
check to gate.py: the built sieve must contain `Vector$fmnVec_u8_set`, and nbody `fmnVec_f64_get` and `fmnVec_f64_set`.
Optionally fail above a fixed peak heap.

### Notes

- N1. Invariant 1 says every chain of links ends at the root of the same buffer. After a flatten, older handles link into the
  new family (section 6 says so). Reword the invariant.
- N2. Section 1 says "Unreached kernels are dropped". In fact unreached *kinds* are dropped, and a reached kind is emitted
  whole: the sieve carries every u8 kernel, used or not.
- N3. Push ignores the capacity from `withCapacity`: at `n === 0` it makes a singleton of capacity 1. The result is correct
  but the reserved space is lost.
- N4. Append counts as one store whatever its length m, yet its block entry keeps m slots. With a byte budget, count m.

## Checks, item by item

1. **Invariants.** 3 and 4: every kernel that calls Elm code fetches the buffer again after each call. Updates call `f`,
   then allocate, then store. 5: the decoders normalize (`x || 0`, `Math.fround`, `BigInt`). 6: the `==` and
   `Debug.toString` wrappers act only on `_FmnVec`. The type checker refuses `compare` on a Vector inside tuples or lists on
   both backends, and JsEqCheck refuses `comparable` at Vector, so `_Utils_cmp` never sees a handle. A probe (sort with NaN,
   -0, Infinity; Float32 and Word64 in typed and `any` vectors; `==` across kinds; nested vectors) equals C.
   7: a `.fmn` program without Vector contains no `_FmnVec` or `_FmnPort` text.
2. **Family cut.** A cut writes only into the copy and adds no link, so a reroot never crosses a cut. A flatten inside the
   old family works as before. Block entries move on a reroot (they are never shared) and a flatten only reads them.
   test_vector.js passes (families of 64 stores, so cuts and reads interleave), and so did my probe:
   30 seeds × 20000 operations with reads of old versions.
3. **Space.** See the budget section below.
4. **Elm-only identity.** jsid: 28 identical. An Elm-only port module (ports of List, Array, record, tuple and `Json.Value`,
   with `==`) is byte-identical to elm0193 in dev mode and with `--optimize`.
5. **Ports.** Each typed fast path takes only a typed array whose every value is valid for the element type: Float32Array
   for Float32, BigUint64Array for Word64, IntN arrays for IntN. Float64Array is the one kind shared by two types. `Vector
   Int64` (an alias) also gets `f64int`: checked, 2.5 is refused. The Word64 limit for a Number (2^53) matches JS-b. I found
   no sibling of the JS-c3 bug. Q5 matches WASM-DESIGN section 9.
6. **Gate numbers.** The output checks are real (jsvec-ports compares exact texts and typed array constructors; its 141
   are 140 data cases plus `init`). The sieve ratio mostly measures retention and GC, not the kernels (see
   the budget section), and S3 applies.

## The budget

These runs use the generated JS with only the starting `c` in `_FmnVec_new` changed (best of 3, plain node).
"bytes" = capacity × `BYTES_PER_ELEMENT` (8 for an Array).

| c0 | sieve | sieve peak heap | n-body | bytes |
|---|---|---|---|---|
| max(64, n) (now) | 1211 ms | 746 MB | 2357 ms | 86 ms |
| n / 8 | 589 ms | 337 MB | 2268 ms | 99 ms |
| bytes / 32 | 327 ms | 62 MB | | |
| **bytes / 64** | **365 ms** | **57 MB** | 2545 ms | 94 ms |
| bytes / 128 | 396 ms | 31 MB | | |
| bytes / 256 | 581 ms | 19 MB | | |

n-body (n = 5, so the floor of 64 applies) and bytes change by no more than noise. All outputs are equal.

**Recommendation: c0 = max(64, ceil(capacity × elementBytes / 64))**, in `_FmnVec_new` and in flatten, with append counting
m stores.
- Cost: one buffer copy per c0 stores, about 64 bytes copied per store when amortized. Each store already allocates a handle
  of about 70 bytes.
- Gain: a held version keeps at most 2·c0 handles, about 2.2 times the buffer's bytes, plus one buffer. Today the limit is
  2·n handles, about 140 times the buffer for Word8.
- The sieve runs 3.3x faster: the GC no longer moves millions of old handles.
- Downside: S1 versions occur once in every c0 versions instead of once in every n.
