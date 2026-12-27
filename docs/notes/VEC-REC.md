# VEC-REC: records in vectors (design, 27 December 2026)

Branch design/vec-rec from d86807156, compiler `bin/elmficINTEG37e`. Hand edits, programs and scripts: `bench/vec-rec`. No compiler code.

## 1. Result

- n-body loses its time in one whole-record copy, not in the pair loop. Copying a record **field by field when it is read** gives the
  whole gain (gcc 0.54x cycles, clang 0.72x). It needs no analysis.
- "Store only the changed fields" gives n-body nothing: both compilers already drop the stores of unchanged Floats.
- Records with a reference field lose more. One extra copy on the **slow path** of `set` gives 0.29x and 0.25x, also without analysis.
- `Vector.get`, push to a vector inside the record, `Vector.set` copies the inner vector at **every push**: quadratic. `Vector.update` does not.
- Recommended before the beta: slices 1 to 3 (about 115 lines and tests). The field rules (a), (b): after it. (c): not at all.

## 2. Where the time goes

**n-body** (2 M steps; `against` 81% of cycles). `pairs` reads body i whole and passes it to `against` by value. The last writes to that body
were `vx, vy` as one 16 byte store and `vz` as an 8 byte store. The copy loads 16 bytes at a time, `(z, vx)` and `(vy, vz)`: each load needs
bytes of two stores, cannot be forwarded and waits until they are in the cache. The wait shows at the first use of the copy, two loads
in the entry of `against`: 77% of its samples. The counter `ls_bad_status2.stli_other` (loads that could not be forwarded): 68 M, with the edit 8 M.
In the loop itself the compilers take the copies apart; what is left there is arithmetic.

**units** (`bench/vec-rec/units`: 7 fields, one a String; `tick` changes one Int, `drift` two Floats, `health` reads one Int). A turn of `tick`:
- `fmn_dup(name)` at the read and `fmn_drop(old.name)` at the store: two writes to another object, for a field that does not change;
- the new record lives in memory, because the slow path `fmn_vector_set(i, &vx, ..)` takes its address: it is stored field by field, then
  copied into the vector in 16 byte pieces, with the stall of n-body (183 M loads);
- `health` counts the name up and down to read an Int.

**lisp** (`HashMap`, vectors of `( Bytes, value )`): `indexFrom` counts the value of each entry up and down to look at the key. The edits
change nothing measurable (0.99 to 1.02x): closure calls and allocation dominate.

**record-in-vector** (repro of request 4): with this gcc no stall is left in it. It no longer shows the problem; use units and n-body.

## 3. Hand edits

G cycles:u (against the original) / G instructions:u. Medians of 5 runs in turn, one pinned thread, Ryzen 7 7840HS, gcc 16.2.1, clang 23.1.8,
`-O2 -ffp-contract=off`. Load 3 to 5, so **cycles are provisional**; instructions were the same in every series. Outputs equal.

| edit | n-body gcc | n-body clang | units gcc | units clang |
|---|---|---|---|---|
| original | 0.83 / 1.66 | 0.83 / 1.49 | 1.18 / 1.68 | 1.09 / 1.60 |
| (a) load only the used fields | 0.46 (0.54) / 1.30 | 0.60 (0.72) / 1.53 | 1.16 (0.96) / 1.58 | 1.06 (0.97) / 1.44 |
| (b) store only the changed fields | 0.83 (0.99) / 1.66 | 0.83 (0.99) / 1.49 | 0.33 (0.27) / 1.28 | 0.28 (0.26) / 1.12 |
| (a) + (b) | 0.46 (0.54) / 1.30 | 0.62 (0.74) / 1.53 | 0.32 (0.26) / 1.18 | 0.27 (0.24) / 0.96 |
| (c): (a) + (b), the record parameter in locals | 0.56 (0.67) / 1.37 | 0.61 (0.73) / 1.56 | - | - |
| **w** field by field copy at a read, no analysis | 0.45 (0.54) / 1.30 | 0.60 (0.72) / 1.53 | 1.16 (1.00) / 1.68 | 1.07 (1.00) / 1.60 |
| **k** the slow path gets the address of a copy | 0.83 (1.00) / 1.61 | 0.83 (1.00) / 1.49 | 0.34 (0.29) / 1.32 | 0.27 (0.25) / 1.00 |
| w + k | 0.45 (0.54) / 1.29 | 0.60 (0.72) / 1.53 | 0.34 (0.29) / 1.32 | 0.28 (0.23) / 1.00 |
| (a) + (b) + k | - | - | 0.19 (0.16) / 0.70 | 0.13 to 0.15 (0.12) / 0.52 |

- (a) helps n-body only because it splits the copy; w does the same without knowing the uses.
- (b) in units, with only its counts removed and the whole record stored: gcc 0.40, clang 0.97. So clang needs the store fixed, which k does.
- (c) is worse than (a) with gcc: it pairs the locals differently and the stalls come back (98 M). One argument for each field (variant p): the same.
- Volatile loads (REUSE-2 2d) do not help: 0.55 to 0.80.
- Against C, n-body, same machine: plain scalar C (gcc-2 of the Benchmarks Game, -O2) 0.42, the AVX program (gcc-9) 0.20. We go from
  2.0x to 1.07x of the scalar C and from 4.1x to 2.2x of the best. The rest is SIMD.

**inner** (`bench/vec-rec/inner`: pushes to a vector in a record in a vector), G cycles: with `set` 10,000 pushes 0.015, 20,000 0.063, 40,000
0.307; with `Vector.update` 40,000 pushes 0.001. `set` with the TAKE rule (edit t): 0.002.

## 4. When it is sound

**w, k** change how C copies a value, not what is copied. Always sound; no pass or checker needs to know.

**TAKE for `set`** (slice 3). `Rc.Reuse.takeCall` moves the references out of a unique vector when the only later use of the vector is
`unsafeSet` at the same index. `set` is left out because out of range it returns the vector, which would then show the placeholder.
That cannot happen here: `unsafeGet i v` has shown that i is in range, and nothing between changes v. So the rule may accept `set` with the
same variable or literal i. It should fire only when a taken reference goes into the value of a **changed** field: in units, where it is only
put back, it costs 10% (gcc) to 17% (clang) more instructions and gains nothing.

**(a) and (b)**, on values, before the counts exist. With `u = unsafeGet i v`:

- (a) if every use of u is a field read, `u.f` becomes `let u_f = (unsafeGet i v).f` at the place of the read. Only reference fields get a count.
- (b) `set i { u | f = e } v` becomes `setFields i { f = e } v`, a new kernel. Conditions: **the same variable v, the same i** (variable or
  literal), and u used otherwise only by field.

As v is an immutable value, both are equalities of values. The cases:

| case | answer |
|---|---|
| shared vector | `setFields` copies the vector first, then stores the fields; the counts of the copy as in `fmn_vector_set` |
| index tests, order | the read proved the range; `setFields` keeps the test until a guard removes it. The new values are computed before it, as now |
| the old record used after the set | its fields are locals read before the store. Used whole after it: refuse (b), else its references need counts again |
| reference fields | unchanged: no dup, no drop. Changed: drop the old one after the store. A changed field that **consumes** the old value (`push x u.items`) needs a take of that field; without it (b) must refuse, or the push copies |
| two elements, i == j | `set i { a \| .. } (set j b v)` with a from v: another vector value, so refuse. If i == j the unchanged fields would be b's. n-body's last write of a is this case and stays whole |
| nested records | a nested record is one field. `{ u \| pos = { p \| x = .. } }` with `p = u.pos` stores all of pos (slice 6: paths) |
| `Vector.update` | becomes `unsafeGet`, `unsafeSet`; (b) applies once the function is inlined. When it is not, the take is already right |
| `Vector.map`, fused iterators | `map` pushes to a new vector: every field is needed. `foldl` with a function not inlined passes the whole record: w only |
| range and stride guards | they know the updates by name. `setFields` needs its untested twin in `RangeGuardCheck` and a row in `HoistCheck.familyUpdate`, else its loops lose the fast copy |

## 5. Place in the pass order

- w, k: the C generator (`CGen.Expr.vectorCall`: `readTo`, `ColdStore.coldSet`; the slow path of `push`). After every pass and checker.
- TAKE for `set`: in the Rc pass, where the rule is. `RcCheck.takeCheck` must accept `set` as the update that ends a take, with its own
  proof that the index and the vector are those of the read.
- (a), (b): a new pass **before Rc** (after `ModelUnpack`, in `Make.hs`). There it is an equality of values, and Rc, `Borrow` and `ReadOrder` place
  the counts. After Rc it would have to find and cancel dup and drop pairs, and the checker would have to follow counts for each field.
- What the checkers must know: RcCheck only the signature of `setFields` (index a scalar, new values and vector owned) and
  `updateKernels`; a checker of its own compares the program with the fields put back, as `ReadOrderCheck` does.
- Not in development builds (`DevBuild.production`), except TAKE for `set`: it changes how time grows with the input.

## 6. Slices

| | slice | lines | expected | when |
|--|---|--:|---|---|
| 1 | w: field by field copy of a flat struct of 3 to 16 fields at `unsafeGet` | 40 | n-body 0.54x gcc, 0.72x clang | before the beta |
| 2 | k: `coldSet` for structs, the same for `push` | 15 | records with references 0.25 to 0.29x | before the beta |
| 3 | TAKE for `set`, changed fields only; checker, faults, a test that counts copies | 60 + 120 test | quadratic to linear | before the beta |
| 4 | (a) before Rc, with its checker | 250 + 100 test | no counts when one field is read; units 6 to 10% fewer instructions | after |
| 5 | (b) `setFields`: kernel, runtime, guards, faults | 350 + 150 test | with 4, on top of 2: units 0.34 to 0.19 | after |
| 6 | paths into nested records | 120 | not measured | after, if a program needs it |
| - | (c) record parameters in locals | - | gcc loses | no |

The line counts are estimates. 1 and 2 change the C of every program with records in vectors, so the identity gates need new references; each
has a switch that gives the old C (`FIRMIANA_NO_RECCOPY`, `FIRMIANA_NO_COLD_STORE`).

**Do 4 and 5 justify work before the beta? No.** After 1 and 2 they give n-body nothing. They give units another 1.8x, but units was written
to show the case, and they touch the kernel table, three checkers and the guards.

Open:
- The stall belongs to the processor; only Zen 4 was measured. WASM and the MT runtime (its counts cost more) were not.
- clang keeps 82 M failed forwards in n-body, at a 16 byte reload of a record from the stack; k does not remove it. Cause not traced.
- `tick` and `drift` test the count in every turn, while n-body's loops test it once at entry (HOIST-1). Cause not traced.

## 7. To repeat

    bash bench/vec-rec/build.sh DIR
    python3 bench/vec-rec/measure.py DIR 5 nbody:o,w,k,wk units:o,k,ab,abk riv:o,w,wk inner:o,t

`hand.py` makes every variant from the generated C (names of elmficINTEG37e). The main edits are kept as diffs: `nbody-w`, `nbody-abc`,
`units-k`, `units-abk`, `inner-t`.

## 8. Slices 1 to 3, built (perf/vec-rec on perf/cs9, `elmficVECREC`)

**1** (`CGen.RecCopy`). Limit: 32 fields. Records of 3 to 48 fields, read whole and passed on: clang never has more instructions
(up to 41% fewer), gcc has the same up to 32 fields, but 2.7% more at 6 to 16 Floats; at 48 gcc's text grows. 16 was no border.
**2** (`CGen.ColdStore`): `set`, `unsafeSet` and `push` of records and tuples.
**3** (`Rc.TakeSet`, checker `TakeCheck`): `Vector.get i v`, then `Vector.set i x v` takes the element out when

- the read stands in a branch where `0 <= i && i < length v` is true for the same names, and neither is bound again;
- `v` is used only by that update, at most one on a path; a path that returns `v` as it is refuses the take;
- the value of a changed field consumes a reference of the old element. References that are only put back or moved do not count.

`TakeCheck` proves the first two again from the finished program, with the scopes of the names, and that an update follows. Faults `aN`: a
wrong index, the index bound again, another vector, the vector changed in between (a swap), a test that lets the length or -1 through.

| instructions | n-body gcc | clang | units gcc | clang | inner gcc | clang | others |
|---|---|---|---|---|---|---|---|
| slice 1 | -21.6% | +3.2% | 0 | 0 | 0 | 0 | 0 |
| slice 2 | -3.0% | 0 | -21.4% | -37.4% | 0 | 0 | -0.2 to +0.1% |
| slice 3 | 0 | 0 | 0 | 0 | -98.9% | -98.8% | 0 |

Others: lisp, calc, unify, parse_json. Cycles: `bench/vec-rec/time.sh` (job vecrec). The own source: C +0.005% and +0.004% (75 reads, 114
updates; slice 3: none). The self-hosted compiler on it, G instructions: CS-9 361.544, slices 1 and 2 361.384, with the new passes 361.556.

Slice 3 has no switch of its own (`FIRMIANA_NO_TAKE=1` stops every take). With the switches of 1 and 2 set, the C of all test and bench
programs is that of `elmficCS9` (994 builds the same, 65 refused by both), except what slice 3 is for: `bench/vec-rec/inner` (native and
WASM) and the new `firmiana-tests/takeset`.

Not covered, both older than these slices:

- `let more = Vector.push x b.items in { b | items = more }` copies at every push, also in `Vector.update`: the update reads the whole of `b`
  after the push. `{ items = more, n = .. }` and `{ b | items = Vector.push x b.items }` do not copy.
- `case Vector.get i v of Just (Node a b) -> ..; _ -> ..`: `get` with a pattern inside the `Just` is not inlined, so nothing is taken.
