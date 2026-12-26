# STR-2: String positions in UTF-16 units on C and WASM

15 December 2026, branch feat/str2 from integ/dec15 a34179c3. Built as section 3 of `STR-1.md` describes, for `.elm` and `.fmn` alike. It
reverses L11 and L22; the order of strings (L12) stays. Views (STR-3) are not part of it.

## Release note

> **String positions now count as in Elm.** On C and WASM `String.length`, `slice`, `indexes`, `Parser` offsets and `Regex` indexes
> count UTF-16 units: an emoji is 2, not 1. A program that added 1 for such a character must add 2, or better
> `String.length (String.fromChar c)`. One difference from Elm remains: cutting an emoji in half gives U+FFFD, so joining the two
> halves does not give it back.

## What changed

- **Header.** `fmn_string.units` replaces `cps`. `units == len` still says ASCII. `FMN_DROP_ALL` checks it, `CGen.CText` writes it for
  literals.
- **`fmn_us_at`** replaces `fmn_us_off`: the byte offset of an index, and whether the index is inside a character. The cache keeps only
  character boundaries (said in the code).
- **`fmn_us_slice`** gives U+FFFD for a half at either end; the length stays `to - from`.
- **`fmn_str_units_of`** counts eight bytes at a time.
- **Parser:** offsets go on by the units of the character, columns by one. **Regex:** the index after an empty match goes on by the units
  of the character it passes.
- **t5:** the kernels already had a code point count of their own (`T5.String.length`, `take`, `drop`; `t5_text.c`). One use was left:
  `Utf8.startsWithChar` looked at `String.left 1`; it now takes the first character. The other uses cut at ASCII characters or at the
  length of a text they just cut off.
- **Overlays and core packages:** only the Regex overlay counted characters. `Cli`, `FileSystem` and `BigInt` cut at ASCII characters.

## Differences from Elm that remain

Only for characters above U+FFFF, each checked by `firmiana-tests/strunits.py`: joining the two halves does not give the character back; the
halves are equal; `uncons` of a half gives U+FFFD; `split ""` gives whole characters; a half is not found in the whole character. Also
Regex `.` (L24) and the order (L12).

The fifth was not in the list of `STR-1.md`. It follows from the first two.

## Cost

`firmiana-tests/strloop/run.py`, 200,000 characters, ms without start-up, elmficINTEG14b and elmficSTR2:

| loop, text | C before | C now | WASM before | WASM now |
|---|---:|---:|---:|---:|
| drop, ASCII | 531 | 531 | 532 | 536 |
| drop, 1 to 3 bytes | 1003 | 997 | 1004 | 1029 |
| uncons, ASCII | 262 | 264 | 266 | 267 |
| uncons, 1 to 3 bytes | 472 | 476 | 478 | 486 |

`String.slice i (i + 1)` for every `i` of 200,000 characters, native, gcc and clang: ASCII 17 % and 8 % faster; 1 to 3 bytes 7 % and 6 %
slower. **Text of which half is emoji: 48 % slower, over the limit of 40 %**, because it has 1.5 times as many positions; one slice costs
the same. Counting a new string is 16 to 22 % faster with gcc and 5 times faster with clang (ASCII, 1 to 3 bytes).

## For the packages workspace

Not changed from here. No package source counts characters by hand. These expectations and texts record the old rule:

- `parser/tests/expect.txt` 4, 5 (`AstralOffset`) and `url/tests/expect.txt` 2, 3 (`AstralLength`): expected to equal Elm now.
- `regex/tests/expect.txt` 4, 5 (`AstralIndex`): the index is Elm's now. Lines 2, 3 and 6 to 9 (`AstralDot`, `AstralPlus`,
  `AstralClass`) stay as far as half a character matches in Elm; their index changes.
- `project-metadata-utils/README.md` 15 and `tests/expect.txt` 2, 3: 40 emoji are 80 again, so too long, as in Elm.
- `docs/DIFFERENCES.md` 10 to 13, 42, 43, 74, 75, 84 to 86, 134.

The library suite `tests/lib` of the workspace has four cases with the old positions (`D-length-utf16`, `D-slice-astral`,
`P-position-astral`, `R-index-astral`). It is a repository of its own that other branches use, so it is not changed:
`firmiana-tests/libexpect.json` holds the new expectations and `libsuite.sh` puts them into its scratch copy.
