# PT-1: one range test before a plain tail loop (design and trial, no compiler change)

C of `elmficINTEG27b` (c7768bc0), one thread, scripts in `bench/pt1/`, every count checked.

## 1. The loops

| loop | sieve 1e10 | Gourdon 1e16 | step | tested index |
|---|---|---|---|---|
| `markStride` | 76% | 2% | stride | `(8*byte+bit)>>6`, update |
| `countedStride` | | 27% | stride | same, get and set; `byte>>6`, update |
| `orWords`, `copyWords` | 16% | | 1 | `source+i`, `source+i+1` read; `first+i` written |
| `sumBlocks` | | 9% | 1 | `b` read, `b+1` written |
| `compact` | | 7% | 1 | `first+t` read; `found` written (not covered) |
| `querySelected`, `pairLoop`, `aLoop` | | 15% | 1, -1 | the counter, read |
| `sumUnset` | | 2% | 1 | `i` read |
| `countWords` | 3% | | 1 | refused: exit is `64*i >= high` |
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
- **`x+s`:** below 2^56 + 2^62, no wrap. The earlier trial (`bench/mt/variants.py`) lacks `s <= 2^62` and is unsafe without it.
- **`a*x+c`:** at most 2^62 + 2^61, no wrap.
- **Shift, last index:** `>>k` is monotone, so every index lies between 0 and that of `end-1`.
- **`bit` outside 0..7:** harmless, only a number in the bound; a negative one fails the test.
- **No turns:** either loop returns at once.
- **Down by 1:** `low >= 0 && x >= low`, first index below the length.

If the test fails, today's loop runs. In both programs it never failed for a loop with work to do (`taken.py`). `model.c` tries every input
at 7 bits: the condition is safe, and removing any term except `x < end` gives a counterexample.

## 3. The data pointer

**It gains nothing; leave it out.** With it gcc emits the same code, and clang executes as many instructions: elements follow the header, at
the vector plus 40. The earlier "test alone gains nothing" probably comes from `standin.py`: it edits named functions, and `markStride` holds
no test. With `update` edited: 49.6 to 34.7 G instructions.

It would be valid only under a HOIST-1 claim: count 1 from entry (atomic test in threaded builds), only `set` or `swap`, no push. A vector
only read is kept by the caller's reference. Generated loops have no yield or kill point. Without the claim an update may copy: the pointer
changes, the length does not, so the range rule needs no uniqueness.

## 4. Where it goes

A second claim form in new modules (`StrideGuard`, `StrideGuardCheck`), sharing `fastBody`, `vectorOf`, the condition's place in C and
`RcCheck`'s pass over F. The proof differs (exit on `x`, no count), so a joint checker would be harder to review. New: F calls copies of
non-loop helpers without the proved test, like HOIST-1's unique clones; and a loop may call another loop.

The checker derives exit, next `x`, unchanged `end`, `s`, `c`, index form and lengths from the body alone. It allows a test-free helper only
in F with a proved index.

It must reject: a changed step, `c` or `end`; `>=` made `>`; a test before the exit; a wrong `a`, `k`, offset or vector; `slice` or `push`
in a turn; a test-free helper called elsewhere. Boundary tests must fail when a needed term is removed.

## 5. Not covered

- **`countAt`:** its index comes from a division; only number theory puts it in the page. Needs a checked fact in the source, or an unsafe
  read. `factorAt` of a selected index: the same.
- **`compact`'s write:** needs a rule "grows by 0 or 1 a turn".

Ceiling with the single reads gone too, 1e16, hand form: 21.75 to 20.50 G cycles.

## 6. Trials

gcc: G instructions / median G cycles (range), 5 to 7 rounds:

| | sieve 1e10 | Gourdon 1e15 | Gourdon 1e16 |
|---|---|---|---|
| today | 49.6 / 9.81 (9.74-10.29) | 24.8 / 6.01 (5.94-6.07) | 104.3 / 25.41 (25.02-25.69) |
| two culls | 38.3 / 8.26 (8.13-9.03) | 23.4 / 5.80 (5.77-5.97) | 98.7 / 24.71 (24.56-25.01) |
| **all accepted** | **32.7 / 7.30** (6.96-7.73) | **22.3 / 5.50** (5.47-5.55) | **92.4 / 23.10** (23.03-23.36) |
| culls by hand | 30.7 / 7.25 (one run) | 21.0 / 5.16 (5.12-5.24) | 87.3 / 21.75 (21.60-22.21) |

Clang, one run, all accepted: sieve 10.80 to 7.97, 1e15 6.31 to 5.27. Text +1.2% (gcc), +1.6% (clang). The hand form's extra gain is neither
the pointer nor statement order; unexplained.

## 7. RT-PERF1

The slowdown is not real. Popcount off, 1e15, 7 rounds: 921cf155 29.46 G instructions, 7.37 G cycles; RTPERF1b 29.15 and 7.30. Generated
code is identical; swapping only the shift functions (part 5) moves the whole 0.31 G, both ways.

## Recommendation

Build it, literal steps included, without the pointer: sieve -26% cycles, Gourdon 1e16 -9% (23.1; gate 23.5). Two sessions: build; tests and
soundness review.

**To decide:** (1) literal steps too? Yes: most of Gourdon's gain. (2) Test-free helper copies? Yes: `markStride` needs them. (3) `countAt`:
checked fact, unsafe read, or leave it? (4) The hand form's extra 6%: a separate task?
