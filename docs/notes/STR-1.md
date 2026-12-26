# STR-1: string loops, suffix views, UTF-16 positions

Base: ficus `cdb280d6`, branch `perf/str1`. Part 1 is implemented; sections 2 and 3 are designs.

## 1. Done: the known count is not counted again

`fmn_us_slice` and `fmn_us_uncons` pass on the code point count they know (`to - from`, `n - 1`). Test:
`runtime/test_ustring_cps.c` (since STR-2 `test_ustring_units.c`). Benchmark: `firmiana-tests/strloop/run.py`. 200,000 characters, ms, start-up subtracted:

| loop, text | Elm (node) | C before | C now | WASM before | WASM now |
|---|---|---|---|---|---|
| dropLeft + uncons, ASCII | 9 | 3260 | 572 | 8356 | 626 |
| dropLeft + uncons, 1 to 3 byte | 8 | 11423 | 1160 | 31045 | 1168 |
| uncons, ASCII | 11 | 3170 | 272 | 8444 | 283 |
| uncons, 1 to 3 byte | 9 | 5465 | 514 | 14796 | 535 |

Both loops are still quadratic: the rest is copied at every step.

## 2. Suffix views

(Decided with the pointer layout and built: `STR-3.md`.)

**Layout.** Every string gets a data pointer: `{ hdr, len, cps, data, bytes[] }`. In an ordinary string `data` points to its own
`bytes`. A view has `nptr = 1`, no bytes, and its parent in the word after `data`. The tag stays `FMN_TAG_STRING`, so tests of the
tag keep working. `FMN_STR(s)->data` compiles unchanged and costs one load instead of an addition, without a branch. The
alternative, a flag tested at every access, keeps the header at 24 bytes but changes every use and adds a branch.

To change by hand: the 8 places that allocate a string, the literals, `fmn_is_leaf` and `fmn_free_slow` (a view releases its
parent), `FMN_DROP_ALL`, and the MT files.

**Literals.** The static struct gets the pointer to its own bytes: 8 bytes and one relocation each in a position independent
executable, nothing at start-up in WASM. A literal can be a parent; its count works as now.

**When to make a view.** Only for a suffix, so the closing NUL stays: `dropLeft`, `right`, `slice` to the end, `trimLeft`, the rest
of `uncons`. Below 256 bytes, copy: such strings fit the pool, and copying costs about 14 ns per KB.

**View of a view.** The parent is always the string that owns the bytes, so the depth is 1 and a release never recurses.

**A small view of a large parent.** V8 has the same retention, so Elm programs already live with it. One rule limits it: when
`uncons` gets a view with count 1 whose parent has no other owner, and the rest is under a quarter of the parent, it copies. Each
copy leaves a parent at most a quarter as large, so a loop copies at most a third of the text in all. `slice` must not use this
rule: `dropLeft pos src` would copy at every step of the last quarter. A long-lived `dropLeft` result therefore keeps its parent.

**Writes into a unique string.** There are none today: `fmn_str_append` always allocates, and every writer fills a string
before anyone else sees it (`fmn_hv_string_seal` has its own tag until then). A future in-place append needs count 1 and
`nptr == 0`; a parent with views has a count above 1, so it is safe.

**Hash, `==`, compare.** They read `len` and `data`; no change.

**Position cache.** Its key becomes the parent. A suffix needs no extra field: its first index is `parent.cps - view.cps`, and the
same holds for bytes. Otherwise each new view would evict the cached string. The cache holds a count on the parent, which the
retention rule must allow for.

**MT.** The crossing walk (`FMN_FOR_KIDS`) must visit the parent, and `fmn_obj_bytes` must know the view's size. A deep copy
turns a view into an ordinary string. A view sent to another thread makes its parent shared.

**FFI, WASM, ports.** Shims get `data` and `len`, with the NUL in place. No JavaScript file reads the string layout. The pointer
is valid for as long as it is now.

**`--rc` checks.** Ownership does not change: `slice` and `uncons` borrow their argument and return an owned string.
`FMN_DROP_ALL` also checks that the parent is not a view and that the view ends where its parent ends.

**Cost for programs with short strings only** (scratch pilot of the new header, C, 12 runs each):

| program | instructions | cycles, median | memory |
|---|---|---|---|
| wordfreq | +0.05 % | +1.8 % | 26.3 to 27.9 MB |
| Dict lookups with 4 byte keys | 0.0 % | +0.8 % | same |

The same pilot with views ran all four loops of section 1 in 4 to 6.5 ms, start-up included. ASan and UBSan reported nothing. It
had neither the retention rule nor the cache change.

**Cheaper ways**

| | fixes | does not fix | cost |
|---|---|---|---|
| Views | both loops, hand-written parsers, backtracking | slices that end before the end of the text | 8 bytes per string |
| Advance a unique string in place | the `uncons` loop, if nothing else holds the text | `dropLeft pos src` (`src` stays in use), backtracking | the same 8 bytes, and `uncons` must own its argument |
| Fuse `uncons (dropLeft n s)` | the `dropLeft` loop, if the rest is unused | the `uncons` loop, a `dropLeft` bound elsewhere | compiler only |

**Recommendation.** Build views with the pointer layout. Skip advancing in place: it needs the same header and fixes less. Fusion
can follow later; it saves two allocations per step.

**Tests.** The runtime test with every suffix of short and long texts, views of views, release in both orders, and the 256 byte and
quarter limits; `stringdiff` with texts over 256 bytes; a case that keeps small views and checks peak memory; views through ports,
FFI and threads (TSan); `--rc` with ASan and `FMN_DROP_ALL`; `strloop` as a gate step that bounds the growth from 100,000 to
200,000 characters.

## 3. Positions in UTF-16 units, text in UTF-8

**What changes.** `length`, `slice`, `left`, `right`, `dropLeft`, `dropRight`, `indexes`, and so `pad`. Parser offsets and Regex
`index` too. Parser columns do not change: Elm already counts one per character (checked on 0.19.3: after `a😀`, column 3, offset
3). C and WASM would then agree with Firmiana's own JavaScript output and with DOM positions such as `selectionStart`.

**Header.** The UTF-16 length replaces `cps`; both are not needed. ASCII is still `units == len`, since every longer character has
fewer units than bytes. Nothing but positions uses the code point count.

**Cost**

| text | effect |
|---|---|
| ASCII | none for positions; the count when a string is made: C the same, WASM 380 to 640 ns per KB |
| no character above U+FFFF | same results as now; an index scan is about 25 to 40 % slower |
| with such characters | the same scan, and the half cases below |

**A slice that cuts an emoji.** Each half becomes U+FFFD. It counts 1, so `length (slice a b s)` is `b - a` as in Elm, and it
prints as Elm's half prints. Such a slice is always a copy.

**Differences that remain:**

- `left 2 s ++ dropLeft 2 s` does not give the emoji back.
- The two halves are equal, and `uncons` gives U+FFFD.
- `split ""` gives whole characters; Elm gives halves.
- Regex `.` matches a whole character (L24).

**Order.** Elm puts characters above U+FFFF before U+E000 to U+FFFF. For String this is a correction after the first different byte;
Char needs it too. It changes `sort` and `Dict` order only for texts that mix the two ranges. I would leave L12 as it is.

**Views and the cache.** Both work with units in place of code points. The cache must also say that an index falls inside a
character. A suffix that starts there is copied, so a loop that adds 1 for an emoji copies once per emoji.

**Work.** About 150 lines in 5 runtime headers (`base`, `string`, `ustring`, `parser`, `regex`), plus the `FMN_DROP_ALL` check and
the length of literals in `CText.hs`. Also the 17 uses of `String.length`, `slice` and `left` in the T5 kernels: they stand for
Haskell's code point functions.

- Tests: `gen_ustring_test.js`, `test_ustring_off`, `test_ustring_cps`, the model in `stringdiff.py` (texts with emoji can then run
  against Elm).
- Cases: `D-length-utf16`, `D-slice-astral`, `P-position-astral`, `R-index-astral`; goldens that print such positions.
- Guide: pages 00 and 04 (4.4, 4.7, 4.9), examples `d-string`, `d-parser`, `d-regex`.

**Against keeping code points.** Code points are simpler, and no slice can cut a character. But a correct Elm program that adds 2
for an emoji breaks without a message, and the same source gives different positions in C and in JavaScript. A Firmiana program that
adds 1 would break instead; `String.length (String.fromChar c)` is right under both rules.

**Recommendation.** Change to UTF-16 units, with U+FFFD for halves and the order unchanged. Do it before views, because both rewrite
`fmn_us_off` and the cache. It reverses L11 and L22, so it is your decision. (Decided and built: `STR-2.md`.)
