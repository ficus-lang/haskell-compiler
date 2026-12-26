# PT-1: one range test before a plain tail loop (design, trial, built)

Built on `perf/pt1` (6e9c53a6, `elmficPT1`) from c7768bc0 (`elmficINTEG27b`), without the data pointer. `FIRMIANA_NO_STRIDEGUARD=1` turns it
off. Not merged. **Open: the compiler's own C grows by 2.27%, over the limit of 2%** (section 6).

## 1. The loops

| loop | sieve 1e10 | Gourdon 1e16 | step | tested index |
|---|---|---|---|---|
| `markStride` | 76% | 2% | stride | `(8*byte+bit)>>6`, update |
| `countedStride` | | 27% | stride | same, get and set; `byte>>6`, update |
| `orWords`, `copyWords` | 16% | | 1 | `source+i`, `source+i+1` read; `first+i` written |
| `sumBlocks` | | 9% | 1 | `b` read, `b+1` written |
| `compact` | | 7% | 1 | not covered: `first+t` read, `found` written |
| `querySelected`, `pairLoop`, `aLoop` | | 15% | 1, -1 | the counter, read |
| `sumUnset` | | 2% | 1 | `i` read |
| `countWords` | 3% | | 1 | not covered: exit is `64*i >= high` |
| `countAt`, both forms | | 36% | no loop | not covered |

Each loop has one exit, `x >= end` (down: `x < low`). Many tests sit in helpers (`markStride`, `markBit`, `update`), which today's pass does
not enter.

## 2. The rule

Accepted: a self tail loop whose first test is that exit; `end` and step `s` are literals or passed on unchanged; `x` goes on as `x+s`.
Index: `(a*x+c)>>k`, literal `a` in 1..64 and `k` in 0..63, `c` unchanged. The vector keeps its length (RangeGuard's LENGTH rule). The test
for the fast loop F:

    x >= 0 && x < end && end <= 2^56 && s > 0 && s <= 2^62
    && c >= 0 && c <= 2^61 && ((a*(end-1)+c)>>k) < length      (each vector and index)

- **Sign:** `s > 0`, so `x` only grows from `x >= 0`.
- **`x+s`:** below 2^56 + 2^62, no wrap. `bench/mt/variants.py` lacks `s <= 2^62`: unsafe.
- **`a*x+c`:** at most 2^62 + 2^61, no wrap.
- **Shift, last index:** `>>k` is monotone, so every index lies between 0 and that of `end-1`.
- **Down by 1:** `low >= 0 && x >= low`, first index below the length.

If the test fails, today's loop runs. In both programs it never failed for a loop with work to do (`taken.py`). `model.c` tries every input
at 7 bits: the condition is safe, and removing any term except `x < end` gives a counterexample.

## 3. The data pointer

Left out: it gains nothing, because elements follow the header at a fixed distance.

## 4. What was built

`StrideGuard` (claims), `StrideGuardCheck` (the proof, from the body alone) and `CGen/StrideGuard` (the condition), after RangeGuard, whose
loops are left alone. `RcCheck` also runs over F. F calls copies of helpers without the proved test, used nowhere else. `c` is computed
first, with the wrapping add; the terms that bound `end - 1` and `a*(end-1)+c` come before them. Counted (`--rc`) builds only.

`countsplit` (sieve and Gourdon in one program): **20 loops accepted**, 10 helper copies: `markStride` (Cull 2, Kept 1), `countedStride`,
`cullPrimes` (2), `copyWords` (2), `orWords`, `setRange`, `bWords`, `sumWords` (2), `sumBlocks`, `sumUnset`, `querySelected`, `pairLoop`, `aLoop`,
`addInto`, `dot`. **30 refused:** exit form 19, vector 5, index 4, end 2.

## 5. Not covered

- **`compact`:** the trial had its read. The test sits in a lifted `let` that captures variables; only helpers without captures are followed.
  Its write needs a rule "grows by 0 or 1 a turn".
- **`countAt`, `factorAt`:** the index needs number theory (decided: they stay).
- `end` equal to `Vector.length v` (`strideZero`, `strideFlip`); `if x < end then loop else exit`; an index `x - 1`.
- A loop calling an unknown function is refused.

## 6. Measurements

gcc, one thread, G instructions / median G cycles (range). Under the exclusive gate lock, but the machine was **not idle: load 2.1 to 4.8**.
"Trial" is the edited C of the design, run in the same rounds.

| | before | after | trial | cycles |
|---|---|---|---|---|
| sieve 1e10 (7 runs) | 49.6 / 9.64 (9.40-10.02) | 29.9 / 7.06 (6.78-7.23) | 32.7 / 7.18 | -27% |
| sieve 1e11 (5) | 569.4 / 122.6 (117.7-126.1) | 365.9 / 91.8 (89.4-96.8) | | -25% |
| Gourdon 1e15 (7) | 24.8 / 6.10 (6.00-6.92) | 22.1 / 5.91 (5.82-6.32) | 22.3 / 5.67 | -3% |
| Gourdon 1e16 (5) | 104.3 / 25.90 (25.74-28.13) | 91.4 / 25.13 (24.42-26.16) | 92.4 / 25.05 | -3% |
| Gourdon 1e17 (3) | 443.1 / 106.7 (105.9-107.0) | 381.5 / 100.8 (99.6-102.3) | | -5% |

**The sieve gains what the trial promised; Gourdon does not.** The design's trial, on a quieter machine, gave 1e15 -8% and 1e16 -9%. At 1e15 the
built form is 4% slower than the trial in the same rounds, with fewer instructions; the cause is not known. The 1e16 runs had the highest
load and overlap; repeat them on an idle machine. With the pass off, output is byte equal to the base compiler's.

Size: C of `countsplit` +2.9%, its gcc text +2.1%.

The compiler's own C: 78,905,632 to 80,700,333 bytes, **+2.27%**. The pass applied to the compiler's code gives almost none of it (+0.003%, on
H22-2's sources): it is the new modules themselves. Peak of the C step 7,597 to 7,799 MB, of 8 GB. Nothing was tuned.

## 7. Tests

Gate step `strideguard` (4.6 minutes): exact counters for claims and refusals; a Python model of the condition with every term's boundary on both
sides, for `a` in {1, 8, 64}, `k` in {0, 6}, up and down; each of the 11 terms left out makes it fail; random programs against the pass off and
`--no-rc`; gcc, clang, tcc, ASan+UBSan, threads, stack depth; 122 faults in claims, bodies and copies rejected. 40 more random programs and a WASM
run passed by hand on feb4e975.

The first gate run (feb4e975) passed 26 steps; `fixedpoint` and `pgwasm` failed on one expression of the fault generator outside the T5 subset. 6e9c53a6
fixes it; `strideguard`, `rcfaults`, `fixedpoint` and `pgwasm` were run again and pass. The other steps were not repeated: `countsplit`'s C is
byte equal between the two.

## 8. For the reviewer

1. `Reenter.comesBack` and the LENGTH rule: can a vector get shorter in a turn?
2. Helper copies: the proof of an index seen through nested helpers and bindings.
3. The condition's order and wrapping (`CGen/StrideGuard.hs`).

**To decide:** accept +2.27%, or make the modules smaller first?
