# HOIST-1: the vector uniqueness test lifted out of loops

Decided rev 556 (S6 elision ii; elision i, a fresh vector, falls out of the same analysis). Branch feat/hoist1 from ficus a5fb266c,
binary bin/elmficHOIST1. C and WASM only; JS unchanged.

## What it does

A self tail recursive function that owns a vector parameter, passes it (updated) to its own tail call and never shares it in the
loop tests its count once, at entry: `v = fmn_vector_own(v, "site")` copies a shared vector there (as its first update would
have done, keeping the capacity), and every update in the loop writes without a test (`KnownUnique`;
`FMN_CHECK_UNIQUE` aborts under `-DFMN_CHECK` if the claim is ever wrong).

- **Unique clones.** A callee that receives a family member at an owned parameter gets a clone that assumes the argument
  unique (`ucAssumed`), so updates two calls deep (GOURDON: markStride → markBit → Vector.update) also lose their test.
- **Fresh vectors.** A vector from `withCapacity`/`repeat`, and what updates derive from it, is unique without a test (elision i).
- **Where the copy goes.** An entry root is kept only when it reaches an update in its own body or in non-loop unique clones. A
  call to a loop that tests the same vector at its own entry does not count, so the outer loop does not copy, and no copy is made
  when the inner loop is never called. Without this rule fannkuch's `flips` made 9! extra copies.

Modules: `Firmiana.Mono.Hoist` (the search: families, keys, greatest fixpoints), `Firmiana.Mono.HoistCheck` (the independent proof,
inside `Firmiana.Mono.RcCheck`), `Ir.UniqueClaim` (`mpUnique`), CGen (`gUniq`, entry line), `runtime/fmn_vector.h` (`fmn_vector_own`).

## Accepted and refused (HoistCheck)

Accepted, if every use of a family member is one of:

- an update kernel at the vector position;
- a borrowed read (`get`, `length`, …);
- a read-only borrowed helper (non-retaining, a greatest fixpoint);
- an owned argument of a unique clone;
- the self tail call;
- a let alias;
- a structure field or constructor argument in an owned position;
- a unique exit.

Refused, so the code stays as today, when the vector is:

- shared inside the loop (kept in a list, used twice): R1, R5, R6, R8;
- captured by a closure: R2;
- logged with Debug: R3;
- returned in a tuple, then reused: R4;
- sent to a port: R7.

Also refused:

- a lifted clone whose captures hold a family member;
- `MOwn` on a family member;
- any name bound twice.

The checker rejects every claim it cannot prove. It also rejects all injected faults (`FIRMIANA_RC_MUTATE=hN`: a root forgotten, a
dup and drop added to the body, a shared local claimed unique).

## Modes and switches

- Default: copy at entry (the decided form).
- `FIRMIANA_HOIST_DISPATCH=1`: at entry, `if (v->rc == 1) return f_unique(...)`; a shared vector runs the unchanged checked body.
  Measured slower: the second copy of each loop defeats GCC's inlining and constant propagation (fannkuch 232 → 247 ms). A test
  in the self tail call cost gourdon +46%, so it was removed. Kept only for comparison.
- `FIRMIANA_NO_HOIST=1` turns the pass off.

## Measurements (median of 5, -O2 -ffp-contract=off; base = elmficHead = a5fb266c sources)

| program | tests before | after (checks + entry) | ms base | hand edit | elmficHOIST1 |
|---|---|---|---|---|---|
| gourdon -s 1e9 | 312,190,807 | 3 + 2,348 | 269 | 226 | 222 (−17%) |
| gourdon 1e12 | 17,544,647 | 965 + ~9.3K | 47 | 42 | 46 |
| fannkuch_vec | 82,937,674 | 0 + 35,662,336 | 227 | 203 | 209 (−8%) |
| nbody (vec) | 25,025,006 | 20,020,006 + ~1.0M | 110 | — | 108 (hot sets not in tail loops) |
| sieve_vec | 16,301,583 | 0 + 564 | 50 | 38 | 48 |
| spectral (vec) | 25,200 | 0 + 84 | 37 | 24 | 38 |
| hamvec | 7,715,000 | 0 + 1,000 | 48 | 45 | 50 (noise) |

vec_copy is unchanged everywhere (no extra copies). All outputs are equal to the base.

## Tests

`firmiana-tests/hoist1/run.py --elm BIN [--san] [--dispatch]` runs 16 cases (A1-A8 accepted, R1-R8 refused). Each case:

- checks the C of the named functions;
- runs with `-DFMN_CHECK -DFMN_DROP_ALL -DFMN_STATS`, plus ASan+UBSan with --san;
- compares the output with `FIRMIANA_NO_HOIST=1`;
- requires every hN fault to be rejected.

Result: 16/16 in both modes under sanitizers.

## C identity

Expected differences against the merge base:

- Every program that embeds `runtime/fmn_vector.h` gains the `fmn_vector_own` hunk (in the suite only wordfreq, both modes;
  listed in `firmiana-tests/identity-expect.txt`).
- Programs with qualifying vector loops also differ in those functions: the entry line, updates without a test, unique clones
  (new clone numbers after the existing ones, placed after their origin).
- effects3, e2review and dx0 are identical.

## HOIST-1b (rev 563): no copy for a loop that may exit before its first update

The copy at entry is made only where the first iteration is sure to need it. Each path through the body, whether it reaches an
exit or the self tail call, must either update the vector or be chosen by tests that do not read its contents. Tests on
counters and on `Vector.length` count as not reading it. Otherwise the loop keeps today's test in each update
(`Hoist.firstIterOk`).

Example of a refused loop: a search whose exit or skip depends on the vector's elements. In R9Early (clearUntil, shared 10K
vector, exits at once), elmficHOIST1 took 46 → 2321 ms with vec_copy 2,000 → 2,000,000. With the fix it is back to the
reference: vec_copy 2,000, 54 vs 55 ms.

The literal rule ("every path updates") would refuse every loop, because each loop has an exit that does not update. A loop
bounded by its counters still copies at entry when called with an empty range. That is accepted.

The C of gourdon, fannkuch_vec and sieve_vec is byte-identical to elmficHOIST1's. The hoist1 runner now also requires vec_copy to
equal the reference's in every case. Result: 17 cases ok under sanitizers.
