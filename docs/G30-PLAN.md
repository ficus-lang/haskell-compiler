# G30: packed sized vectors (plan)

Branch `feat/g30` from `ficus` bcf4af18. A `Vector` of `Int8 Int16 Int32 Word8 Word16 Word32 Float32` stores its elements at
their natural width (1, 2, 4 bytes; `Float32` as C `float`). Values outside vectors keep the 8 byte slot; a read widens, a write
narrows, exactly. `Int Float Word64` and every other element are unchanged, so programs without such vectors keep their C text. Records of sized fields in a vector are out of scope.

New module `Firmiana.Mono.VecStore`: `Store = Slot | Narrow Sized` from the exact element type (overlay types only, as E3c M1):
the storage C type, narrowing and widening texts.

Sites and changes:

* **CGen `vectorCall`** (`unsafeGet unsafeTake set unsafeSet swap unsafeSwap push repeat withCapacity`): `esize` and
  `FMN_VECTOR_AT` use the storage type; the stored temporary is of the storage type.
  `empty` (`kernelValue`) likewise.
* **Runtime vector kernels** (`fmn_vector.h`: set, push, swap, copy, slice, append, take; `fmn_rt.h` drop/check): already generic on
  `esize`; no change.
* **Sort**: sized keys sort through `HVecCmp` (address comparator, now reading the storage type); `sortWith`'s `HVecSortCmp`,
  `fromList`/`toList` (`HVecFromList`, `HVecToList`) get the `Store` in their key. `fmn_sort.h` is generic on `esize`.
* **Structural helpers** on `Vector e` (eq, compare, hash, `Debug.toString`): read with the storage type.
* **Ports** (`fmn_ports_fmn.h`): every element kind is zero copy: `fmn_hv_vector_alloc` makes the Vector itself at
  `fmn_el_size`; the narrowing/widening loops go.
  CGen's JSON array decoder of a raw kind stores through the storage type.
* **FFI** (`FfiMap`, `fmn_ffi_vec.h`): every kind is a view of the Vector's data (no staging buffer); `fmn_ffi_vector_alloc`
  allocates `n * width` with `esize = width`; `fmn_ffi_vector_finish` only checks kind and single return.
* **WASM**: `fmn_wasm_vec.c` and `fmn_wasm_shim.js` already pass natural width data through the `fmn_hv_vector*` API; only
  comments change.
* **Bytes**: no kernel converts between `Bytes` and `Vector`; nothing changes.
* **JS backend**: unchanged.

Tests: the gates `runtime attach sized-fuzz jsc jsvec-ports effects-e2 effects-e3 wasm-ports ffi e1p-identity` (nq, with
`affected`), and a new step `g30`: per kind, the generated C uses `sizeof(<natural type>)`, and the peak memory of a program
holding a 4 * 10^6 element vector exceeds the empty program's by about `n * sizeof` (not `8 n`). Intended C text changes
(programs with narrow vectors, ports or flags, pure externs) go in `firmiana-tests/identity-expect.txt`.

Benchmark: `bench/gourdon` (`-s` and counting) at 10^10 and 10^16, time and peak RSS, built with the merge base reference and
with the G30 binary.

## Results (2026-12-03, bin/elmficG30a)

Built as planned; no wasm32 runtime change was needed. Local runs: attach g30-ops-* 7/7 (C and WASM, output equal to the merge
base), g30 10/10 (the merge base fails the 7 narrow kinds), ffi 101/101, effects-e3 ok, wasm-ports 183/183, runtime ok,
e1p-identity ok, t1a identity: 50 port/flag C texts differ (listed). `effects_e3c.py` (not a gate) fails c_elm_port_int8 and
c_fmn_js on the merge base too (ELM-STRICT, JS sized modules): stale expectations, not G30.

Gourdon (bench/gourdon, gcc -O2 -mpopcnt, best of 3, before/after interleaved on a loaded machine; before = merge base build):

| run          | time before | time after | peak RSS before | peak RSS after |
|--------------|------------:|-----------:|----------------:|---------------:|
| 10^10        |     < 0.01 s |    < 0.01 s |          2.7 MB |         2.4 MB |
| 10^16        |      7.33 s |     6.81 s |         27.3 MB |        12.8 MB |
| -s 10^10     |      3.34 s |     3.11 s |          3.5 MB |         3.4 MB |
| -s 10^11     |     38.5 s  |     37.8 s |          3.5 MB |         3.7 MB |

`-s 10^16` is not measurable (about 46 days at the 10^10 rate); 10^11 is given instead. The sieve's times are within noise.
