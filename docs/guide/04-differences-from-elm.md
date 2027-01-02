# 4. Where Firmiana differs from Elm 0.19.3

Ask for `2 ^ 53 + 1`. Firmiana prints `9007199254740993`. Elm 0.19.3 prints `9007199254740992`, one short, because it
keeps the number in a form that cannot hold every whole number of that size (4.2).

This is one of the places where the two differ. The goal is that a program that compiles with Elm 0.19.x
compiles with Firmiana and prints the same bytes. This page lists every place where it does not, and why.

Some words used all through the page:

- The **library decisions** are numbered L0 to L48. Each records one choice about the standard library. They are all
  listed in 4.6.
- A **kernel** is the part of a library that is written in the language underneath (JavaScript in Elm) and not in Elm.
- A **total** function gives a result for every input: it never crashes or runs for ever.
- Where a block says "Elm 0.19.3 prints", it is real output.

The rule behind most differences (L0): where Elm's kernel is wrong against its own documentation or arithmetic,
Firmiana gives the right answer, unless published packages depend on the wrong behaviour (then Elm's behaviour is kept,
and said so). Library functions are total: where Elm would crash, loop or give a `NaN` ("not a number", the result of
`0 / 0`) typed as `Int`, Firmiana gives a defined result.

**JavaScript output keeps Elm's semantics** (its meaning). `--output=x.js` and `--output=x.html` are Elm 0.19.3's
generator (numbers held as doubles, 32 bit `Bitwise`, Elm's division by zero), and none of the changes of 4.2 to 4.8
applies there. It differs from Elm's only where Elm's output has a bug, listed in 4.11 (checked by a suite that compares
the JavaScript, and by comparing runs over a large set of published packages).

## 4.1 What compiles to C and WebAssembly

```sh
fmn make src/Hello.fmn --output=hello
```

This builds a native program from the `src/Hello.fmn` of chapter 1. `--output=hello.wasm` builds a WASI command (a
WebAssembly program that runs outside a browser), and `--output=hello.c` writes C source. `.elm` files build too. Programs that use `Platform.worker`, ports,
`Task`, `Process`, `Time`, `Html` and `Browser` compile; a browser program runs in a page (WebAssembly). Command line
programs are in chapter 6. A program that reaches something the C output does not have stops with a message that says
what it is.

`elm/json`, `elm/bytes`, `elm/parser`, `elm/random` and `elm/regex` are built in (their kernels are in the runtime, the
support code inside every compiled program), so an application that uses them, even only through another package, compiles
(L42). A project module that imports one of them without a dependency gets Elm's own error. Every example here has
`elm/core` and `elm/json` in its `elm.json`.

## 4.2 Int is 64 bit

<!-- guide: d-int/Main.fmn -->
```elm
        _ =
            Debug.log "2 ^ 40" (2 ^ 40)

        _ =
            Debug.log "2 ^ 62 * 2" (2 ^ 62 * 2)

        _ =
            Debug.log "9223372036854775807 + 1" (9223372036854775807 + 1)

        _ =
            Debug.log "4294967296 * 4294967296" (4294967296 * 4294967296)

        _ =
            Debug.log "2 ^ 53 + 1" (2 ^ 53 + 1)

        _ =
            Debug.log "truncate 1.0e10 * 1.0e10" (truncate (1.0e10 * 1.0e10))
```

<!-- guide-out: d-int -->
```text
2 ^ 40: 1099511627776
2 ^ 62 * 2: -9223372036854775808
9223372036854775807 + 1: -9223372036854775808
4294967296 * 4294967296: 0
2 ^ 53 + 1: 9007199254740993
truncate 1.0e10 * 1.0e10: 9223372036854775807
```

Elm 0.19.3 prints other numbers for the same program:

<!-- guide-out: d-int elm -->
```text
2 ^ 40: 1099511627776
2 ^ 62 * 2: 9223372036854776000
9223372036854775807 + 1: 9223372036854776000
4294967296 * 4294967296: 18446744073709552000
2 ^ 53 + 1: 9007199254740992
truncate 1.0e10 * 1.0e10: 1661992960
```

`Int` has 64 bits on every target, not 32 or 53 (L2). Arithmetic wraps
around: a result too large for 64 bits comes back from the other end (two's complement). An integer literal (a number
written in the program) above 9223372036854775807 is a compile error:

<!-- guide: d-literal/Main.fmn -->
```elm
    Debug.log "big" 9223372036854775808 |> always ()
```

<!-- guide-out: d-literal err -->
```text
-- INTEGER TOO LARGE ---------------------------------------------- src/Main.fmn

This integer is too large for an `Int`:

6|     Debug.log "big" 9223372036854775808 |> always ()
                       ^^^^^^^^^^^^^^^^^^^
An `Int` is a 64 bit number, so the largest literal is 9223372036854775807 (2^63
- 1).
```

The smallest `Int` has no literal: write `-9223372036854775807 - 1`. Only C builds give this error; the JS output keeps Elm's.

In Elm, numbers are doubles (floating point numbers, exact for whole numbers only up to 2^53), and `truncate` gives a
32 bit result. A program that relied on Elm's rounding above 2^53 (hashes computed in doubles, for instance) prints
different numbers. So does a package with its own copy of the generator of `elm/random`, such as
`NoRedInk/elm-random-pcg-extended`, and the UUID packages built on it (`elm-uuid`): the generator multiplies above 2^53,
where Elm rounds and our `Int` is exact. In C and WebAssembly programs the same seed then gives other numbers than in Elm.
`elm/random` itself gives the same numbers as Elm (L31). `String.toInt "9007199254740993"` is `Just 9007199254740993`
(Elm: `...992`, L14). An overflow is not reported.

`Float` is the C `double`; printing equals JavaScript's `Number.toString` (the runtime has its own shortest round-trip
printer: it prints the shortest text that reads back as the same number). `sin`, `cos`, `pow` and the other math
functions are ports of the ones in node (V8's fdlibm), so the digits equal Elm on node (L18). One exception: `pow`, and
so `^` on `Float`, gives the digits of node 20 and 22. Newer JavaScript engines (seen in node 26.9.0, V8 14.6) compute it
in another way, and the last digit of some results differs there: `7.7 ^ 7.7` is 6698515.765072519 here and on node 20,
and 6698515.765072518 on node 26. Elm's own output differs in the same way between the two engines.

## 4.3 Division, powers and rounding are total (L1, L2, L4, L5)

<!-- guide: d-div/Main.fmn -->
```elm
        _ =
            Debug.log "10 // 0" (10 // 0)

        _ =
            Debug.log "modBy 3 -7" (modBy 3 -7)

        _ =
            Debug.log "2 ^ -1" (2 ^ -1)

        _ =
            Debug.log "-1 ^ -3" ((-1) ^ -3)

        _ =
            Debug.log "round (0 / 0)" (round (0 / 0))

        _ =
            Debug.log "floor (-1 / 0)" (floor (-1 / 0))

        _ =
            Debug.log "logBase 10 1000" (logBase 10 1000)
```

<!-- guide-out: d-div -->
```text
10 // 0: 0
modBy 3 -7: 2
2 ^ -1: 0
-1 ^ -3: -1
round (0 / 0): 0
floor (-1 / 0): -9223372036854775808
logBase 10 1000: 3
1 / 0: Infinity
```

Elm 0.19.3 prints:

<!-- guide-out: d-div elm -->
```text
10 // 0: 0
modBy 3 -7: 2
2 ^ -1: 0.5
-1 ^ -3: -1
round (0 / 0): NaN
floor (-1 / 0): -Infinity
logBase 10 1000: 2.9999999999999996
1 / 0: Infinity
```

- **L1** `x // 0`, `modBy 0 x` and `remainderBy 0 x` are all 0. Elm: `modBy 0` crashes ("Cannot perform mod 0"),
  `remainderBy 0 5` is `NaN` typed as `Int`. (So `x == (x // y) * y + remainderBy y x` does not hold for `y = 0`.)
  `Float` division follows the usual floating point rules (IEEE), as in Elm (`1 / 0` is `Infinity`).
- **L2** `floor`, `round`, `truncate`, `ceiling` of NaN give 0 and of plus or minus infinity the largest or smallest `Int`.
- **L4** `Int ^ negative` is the truncated integer (the part after the point is dropped): 0 for a base of magnitude above 1,
  exact for 1 and -1 (Elm: `2 ^ -1` is 0.5 in an `Int`).
- **L5** `logBase` uses `log2` and `log10` for the bases 2 and 10, so `logBase 10 1000` is exactly 3.

`modBy` by 0 in Elm stops the program:

<!-- guide: d-modby-zero/Main.fmn -->
```elm
    Debug.log "modBy 0 5" (modBy 0 5) |> always ()
```

<!-- guide-out: d-modby-zero elm -->
```text
RUN ERROR: Error: Cannot perform mod 0. Division by zero error.
```

Firmiana prints `modBy 0 5: 0` for the same program, and `remainderBy 0 5: 0` where Elm prints `NaN`.

## 4.4 Strings and Chars (L8, L9, L12, L14)

<!-- guide: d-string/Main.fmn -->
```elm
        _ =
            Debug.log "length \"a😀b\"" (String.length "a😀b")

        _ =
            Debug.log "slice 1 2" (String.slice 1 2 "a😀b")
```

<!-- guide-out: d-string -->
```text
length "a😀b": 4
slice 1 2: "�"
left 2: "a�"
left 2 ++ dropLeft 2: "a��b"
indexes "b": [3]
toList: ['a','😀','b']
reverse: "b😀a"
compare: LT
toUpper: "STRASSE"
Char.toUpper: 'ß'
toInt: Just 9007199254740993
```

Elm 0.19.3 prints:

<!-- guide-out: d-string elm -->
```text
length "a😀b": 4
slice 1 2: "�"
left 2: "a�"
left 2 ++ dropLeft 2: "a😀b"
indexes "b": [3]
toList: ['a','😀','b']
reverse: "b😀a"
compare: GT
toUpper: "STRASSE"
Char.toUpper: 'SS'
toInt: Just 9007199254740992
```

Strings are stored as UTF-8 (a text encoding that uses one to four bytes per character), but positions count as in Elm,
in **UTF-16 units**. That is why the emoji above counts as two: a character with a number above U+FFFF, such as an emoji,
takes two units. This holds for `String.length`, `slice`, `left`, `right`, `dropLeft`, `dropRight`, `pad`, `indexes`, the
offsets of `Parser` and the `index` of a `Regex` match. `String.length` and indexing take the same short time whatever the
length (O(1)) for plain ASCII text, and are fast for the rest (the runtime remembers positions it has worked out).

**The main difference: cutting a character above U+FFFF in half gives U+FFFD (`�`, the "replacement character"), so
joining the two halves does not give it back as it does in Elm.** A half still counts 1, and prints as Elm's half prints.
Cut at the positions that `indexes`, `Parser` or `String.length (String.fromChar c)` give, and it does not happen.

`dropLeft`, `right`, `trim` and the rest that `uncons` gives do not copy a long text: the result points into the text it
was cut from, so a loop that takes a text apart is fast. **A short rest therefore keeps its whole long text in memory**,
as in JavaScript engines. To keep only a small part of a large text for a long time, store `s ++ ""`: this makes a copy of
its own.

(In the output, `compare: LT` is `compare "\u{FF5E}" "😀"`. By **code point** (the number of the character) `U+FF5E` is
below `U+1F600`; by UTF-16 unit it is above the first half of the emoji, `D83D`, called a surrogate.)

What else differs, only for characters above U+FFFF: the two halves are equal, and are not found in the whole character;
`String.split ""` gives whole characters; `.` in a `Regex` (a regular expression, a pattern for searching text) matches
the whole character (L24); and strings compare by code point (L12).

- **L8** `String.toUpper` and `toLower` use the full Unicode mapping (tables pinned to Unicode 15.1: `ß` to `SS`).
  `Char.toUpper 'ß'` is the simple one code point mapping, so it stays `'ß'`. Elm answers `'SS'`, a `Char` of two units.
- **L9** `Char.fromCode` of a surrogate, a negative number or a value above `0x10FFFF` gives U+FFFD. A surrogate in a
  literal (`"\u{D800}"`, `'\u{D800}'`) is a compile error. Elm accepts both.

<!-- guide: d-char/Main.fmn -->
```elm
        _ =
            Debug.log "fromCode 0xD800" (Char.toCode (Char.fromCode 0xD800))
```

<!-- guide-out: d-char -->
```text
fromCode 0xD800: 65533
fromCode -1: 65533
fromCode 0x110000: 65533
fromCode 0x1F600: '😀'
```

Elm gives `NaN` for the first line (the other three equal).

- **L7** `Char.isAlpha`, `isUpper` and the like stay ASCII only (plain English letters), as in Elm.
- **L13** `words` and `lines` keep Elm's results.
- **L14** `toInt` and `toFloat` keep Elm's grammar (the forms of text they accept); only the 2^53 precision bug is fixed
  (they read in 64 bit, and a number too large is `Nothing`).
- **L15** `sort`, `sortBy`, `sortWith` are stable: elements that compare as equal keep their order (documented).
- **L16** `Debug.toString` keeps Elm's escapes.

### 4.4.1 UTF-8 bytes: Utf8

A file or a network message holds text as **bytes** (whole numbers from 0 to 255). The module `Utf8` turns a `String`
into its bytes, and bytes back into a `String`:

<!-- guide: d-utf8/Main.fmn -->
```elm
module Main exposing (main)

import Platform
import Utf8
import Vector
import Word8


report : () -> ()
report _ =
    let
        bytes =
            Utf8.encode "hé😀"

        _ =
            Debug.log "byte count" (Vector.length bytes)

        _ =
            Debug.log "bytes" (List.map Word8.toInt (Vector.toList bytes))

        _ =
            Debug.log "decoded" (Utf8.decode bytes)

        bad =
            Vector.fromList (List.map Word8.fromInt [ 104, 105, 255, 33 ])

        _ =
            Debug.log "bad bytes" (Utf8.decode bad)
    in
    ()


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( report (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
```

<!-- guide-out: d-utf8 -->
```text
byte count: 7
bytes: [104,195,169,240,159,152,128]
decoded: Ok "hé😀"
bad bytes: Err 2
```

- `Utf8.encode text` gives the bytes of the text, as a `Vector Word8`. A [`Vector`](03-vector.md) is a row of values that
  you reach by position. A `Word8` is a whole number from 0 to 255.
- There are 7 bytes for three characters: `h` takes one, `é` two, the emoji four. So the number of bytes is not
  `String.length`, which says 4 here (see above).
- `Utf8.decode bytes` gives `Ok` with the text. If the bytes are not valid UTF-8, it gives `Err` with the position of the
  first bad byte, counted from 0. Here that is `Err 2`: the byte 255 never occurs in UTF-8. Nothing is repaired or left out.

Limits:

- `Utf8` can be imported in `.fmn` files only.
- A text with a character cut in half (see above) has no bytes for that half. `encode` writes `�` (U+FFFD) instead. Such
  a text can differ between JavaScript output and the other two, so its bytes can differ too.
- A module of your own called `Utf8` wins over this one. A project with its own module `Vector` cannot use `Utf8`.

## 4.5 Bitwise and Bitwise64 (L6, L19)

<!-- guide: d-bitwise/Main.fmn -->
```elm
        _ =
            Debug.log "shiftLeftBy 40 1" (Bitwise.shiftLeftBy 40 1)

        _ =
            Debug.log "shiftLeftBy 31 1" (Bitwise.shiftLeftBy 31 1)
```

<!-- guide-out: d-bitwise -->
```text
shiftLeftBy 40 1: 256
shiftLeftBy 31 1: -2147483648
and 0xFFFFFFFF 0x1FFFFFFFF: -1
complement 0: -1
shiftRightZfBy 0 -1: 4294967295
shiftRightBy 1 -8: -4
```

These work on the **bits** of a number. `Bitwise` is exactly Elm's, 32 bit, so hashing and random-number code that relies
on the 32 bit wrap keeps working. The shift count is taken `& 31` (only its lowest 5 bits are used, L19). Elm prints the
same six lines.

Firmiana adds a module **`Bitwise64`** (`.fmn` files; `import Bitwise64`) with the same seven functions
(`and or xor complement shiftLeftBy shiftRightBy shiftRightZfBy`, count first) on the whole 64 bit `Int`, count taken
`& 63`. `shiftRightZfBy` returns the 64 bit pattern read back as a signed `Int`.

<!-- guide-out: d-bitwise64 -->
```text
shiftLeftBy 40 1: 1099511627776
shiftLeftBy 63 1: -9223372036854775808
and 0xFFFFFFFF 0x1FFFFFFFF: 4294967295
complement 0: -1
shiftRightZfBy 0 -1: -1
shiftRightZfBy 1 -1: 9223372036854775807
shiftRightBy 1 -8: -4
shiftLeftBy 64 1: 1
```

`Bitwise64` does not exist in Elm. A module `Bitwise64` of your own wins over it (see 3.6).

### 4.5.1 The bit operators `&&&` `|||` `^^^` `<<<` `>>>` (`.fmn` files only)

<!-- guide: d-bitops/Main.fmn -->
```elm
pack : Int -> Int -> Int
pack hi lo =
    hi <<< 32 ||| lo
```

`.fmn` modules have five bit operators, without an import. A `.elm` module does not have them (Elm's `I do not recognize
the (&&&) operator`), and a module `Bits` of your project or of a package takes their place (its names are imported as
usual; the operators are then unknown).

| Written | Means | Level and grouping |
| --- | --- | --- |
| `x <<< n` | `shiftLeftBy n x` | `infix left 8` |
| `x >>> n` | `shiftRightBy n x` | `infix left 8` |
| `x &&& y` | `and x y` | `infix right 7` |
| `x ^^^ y` | `xor x y` | `infix right 6` |
| `x \|\|\| y` | `or x y` | `infix right 5` |

"Level" says which operator binds its arguments first: a higher number first. "left" and "right" say from which side a
chain of the same level is grouped.

Note the argument order: the value is on the left of a shift, but it is the **second** argument of `shiftLeftBy` and
`shiftRightBy`, as everywhere in Elm.

**Grouping.** Shifts bind tightest, then and, then xor, then or, as in C and Haskell, and all of them bind tighter than the
comparisons: `x &&& mask == 0` is `(x &&& mask) == 0`, and `hi <<< 32 ||| lo` is `(hi <<< 32) ||| lo`. Unlike C, shifts and
`&&&` bind tighter than `+` and `-`, and shifts tighter than `*`: `x <<< 2 + 1` is `(x <<< 2) + 1`. `a ^^^ b * c` and
`a ||| b + c` do the arithmetic first. Mixing an operator with the arithmetic operator of its own level (`&&&` with `*`, `/`
or `//`; `^^^` with `+` or `-`; a shift with `^`) is Elm's error "You cannot mix (*) and (&&&) without parentheses".

**Types.** The operators work on every type that has the attached functions of the table, as `+` does with `add` (chapter 2):
`Int` (64 bit; `>>>` keeps the sign), `Int8`, `Int16` and `Int32` (`>>>` keeps the sign), `Word8` to `Word64` (`>>>` brings
in zeros), and your own types that define them. A shift count is taken modulo the width of the type: `1 <<< 64` is `1` for an
`Int`, and `n <<< 8` is `n` for an `Int8`. `complement` and `shiftRightZfBy` stay ordinary functions.

<!-- guide-out: d-bitops -->
```text
low: "52"
pack: "21474836487"
xor: "6"
1 <<< 40: "1099511627776"
-8 >>> 1: "-4"
1 <<< 64: "1"
Int8 -100 <<< 8: "-100"
```

**JavaScript.** An `Int` result is the same as in C and WebAssembly as long as the values stay within plus or minus 2^53, as
for all `Int` arithmetic in JavaScript output; the operators compute on the 64 bit pattern, not with JavaScript's 32 bit
operators. `Word64` is exact on every target.

**`Float` has no bit operators:**

<!-- guide-out: d-bitops-float err -->
```text
The (&&&) operator needs a type that has an attached `and` function, and `Float`
does not have one.
```

## 4.6 The library decisions L0 to L48

This table is for looking things up; you can skip it. Elm's behaviour is kept unless a row says otherwise. "Kept" means a
known Elm quirk (odd behaviour) that packages depend on. An **astral** letter is one above U+FFFF, and a **lone
surrogate** is half of such a character on its own.

| id | topic | Firmiana |
|---|---|---|
| L0 | kernel bugs | fixed, not copied, unless packages depend on them (refined at L33) |
| L1 | `//`, `modBy`, `remainderBy` by 0 | all 0 (4.3) |
| L2 | `floor`/`round`/`truncate`/`ceiling` of NaN, infinity; Int literal range | saturate; NaN is 0; literal above 2^63-1 is an error (4.2) |
| L3 | NaN ordering | as Elm (`compare` gives GT) |
| L4, L5 | `Int ^ negative`, `logBase` | truncated integer; exact for 2 and 10 |
| L6 | `Bitwise` | stays 32 bit; `Bitwise64` is new (4.5) |
| L7, L13, L16 | Char classes, `words`/`lines`, `Debug.toString` escapes | as Elm |
| L8, L9 | case mapping, `Char.fromCode`, surrogate literals | full Unicode mapping; U+FFFD; literal error (4.4) |
| L10 | Int literals | covered by L2 (the library cases carry the number L10) |
| L11 | string length, slices, indexes | UTF-16 units, as Elm; half a character is U+FFFD (4.4) |
| L12 | string comparison | by code point (4.4) |
| L14 | `toInt`, `toFloat` | Elm's grammar, 64 bit exact |
| L15 | sorting | stable |
| L18 | `sin`, `cos`, `pow`, ... | V8's fdlibm ported: same digits as Elm on node; `pow` as node 20 and 22, newer engines can differ in the last digit (4.2) |
| L19 | shift counts | low 5 bits (`Bitwise`), 6 bits (`Bitwise64`) |
| L20 | `Json.Encode` of NaN, infinity | `null`, as Elm |
| L21 | `Decode.int`, `Decode.float` | integers exact to 2^63-1 and `Nothing` beyond; `float` rounds (4.7) |
| L22 | `Parser`, `Regex` offsets, columns, match indexes | as Elm (4.4) |
| L23 | `Bytes.Decode.string` on invalid UTF-8 | `Nothing` where Elm gives it, else `Just` with U+FFFD for each invalid part (as `TextDecoder`) where Elm returns a wrong string (4.7) |
| L24 | `Regex` engine | ECMAScript subset backtracking matcher in the runtime (4.7) |
| L25, L26, L33, L34 | `Parser.int`/`float` edge cases, `deadEndsToString`, `chompUntil`, `lineComment`, `getIndent` | kept: Elm's actual behaviour (`123a` is `Ok 123`, `TODO deadEndsToString`, `getIndent` starts at 1); `multiComment NotNestable` fixed |
| L27 | `Json.Decode.errorToString` | ported exactly; one fixed wording for text that is not JSON |
| L28 | `Decode.index` with a negative index | fails like an index too large |
| L29, L30 | printing `Bytes`, `Regex`; `Regex.split` with groups | `<N bytes>`, `{}`; groups ignored, as Elm |
| L31 | `elm/random` stream | as Elm: the same numbers for the same seed |
| L32 | `Random.float lo hi` with `lo > hi` | swaps the bounds (Elm returns values outside the range) |
| L35, L36 | JSON object key order; `field "length"` on an array | as Elm: integer keys first ascending, then insertion order; accepted |
| L37 | `==` on decoders holding a constant | `False` for lists, tuples, records, `Maybe` (deviation, no package depends on it) |
| L38 | Json `Int` equal to `Float` | as Elm |
| L39 | negative width in `Decode.bytes`, `Decode.string` | fails (Elm gives `Just ""` for `string`) |
| L40 | lone surrogate escape in JSON text | U+FFFD |
| L41 | JSON nesting limit | 1,000,000 levels (2000 without the big stack), then a clean error |
| L42 | json, bytes, parser, random, regex | built in for C; reached through a package is fine |
| L44 | named groups `(?<n>..)`, `\k<n>` | work (numbered); Elm gives a wrong `Match` to `replace` callbacks |
| L45 | `\p`, `\P` | identity escapes, as Elm |
| L46 | case-insensitive matching of astral letters | by code point (Elm folds halves) |
| L47 | `split` on empty text | `[""]` or `[]`; Elm: `[""]` or a RangeError (4.7) |
| L48 | regex resource limits | a step budget, then a message and exit code 1 (4.8) |

There is no L17 (the entry was removed: Elm's `Debug.toString` field order is already alphabetical).

## 4.7 The kernels: Json, Parser, Bytes, Regex, Random

**Json** (reading and writing the JSON data format):

<!-- guide: d-json/Main.fmn -->
```elm
        _ =
            Debug.log "int beyond 2^53" (D.decodeString D.int "9007199254740993")
```

<!-- guide-out: d-json -->
```text
int beyond 2^53: Ok 9007199254740993
int beyond 2^63: Nothing
keys: Ok [("2",4),("10",2),("b",1),("a",3)]
encode NaN: "null"
```

Elm 0.19.3 prints `Ok 9007199254740992` and `Just 9223372036854776000` for the first two (L21), and the same for the last two.

**Parser:**

<!-- guide: d-parser/Main.fmn -->
```elm
p1 : Parser ( Int, Int )
p1 =
    Parser.succeed Tuple.pair
        |. Parser.chompIf (\c -> c == '😀')
        |= Parser.getCol
        |= Parser.getOffset
```

<!-- guide-out: d-parser -->
```text
chompIf: Ok (2,2)
chompWhile: Ok (2,2)
symbol: Ok (2,2)
```

Each pair is (column, offset) after the character 😀, as in Elm: one column, two UTF-16 units.

**Regex.** The pattern syntax is the ECMAScript (JavaScript) subset of L24: classes, anchors, groups, backreferences,
lookahead and lookbehind, lazy quantifiers, `\b \d \w \s`, and the case-insensitive and multiline flags.

<!-- guide: d-regex-empty/Main.fmn -->
```elm
    Debug.log "split x* on empty text" (Regex.split (Maybe.withDefault Regex.never (Regex.fromString "x*")) "") |> always ()
```

<!-- guide-out: d-regex-empty -->
```text
split x* on empty text: []
```

Elm: `RangeError: Invalid array length` (L47). `Regex.split "," ""` is `[""]` in both.

**Bytes:**

<!-- guide: d-bytes/Main.fmn -->
```elm
        bad =
            E.encode (E.sequence [ E.unsignedInt8 0xC3, E.unsignedInt8 0x28 ])
    in
    Debug.log "decode string" (D.decode (D.string 2) bad) |> always ()
```

<!-- guide-out: d-bytes -->
```text
decode string: Just "�("
```

The bytes C3 28 are not valid UTF-8 text. Elm decodes them to `Just "è"` (a wrong string); Firmiana replaces each largest
invalid part by U+FFFD, as the web's standard `TextDecoder` does (L23). Both give `Nothing` when the first byte of a
character asks for more bytes than the `Bytes` value has left.

**Random:**

<!-- guide: d-random/Main.fmn -->
```elm
        ( c, _ ) =
            Random.step (Random.float 10 0) s2

        ( d, _ ) =
            Random.step (Random.float 0 10) s2
    in
    Debug.log "draws" ( a, b, c == d ) |> always ()
```

<!-- guide-out: d-random -->
```text
draws: (723,823,True)
```

The two `Random.int` draws from seed 42 equal Elm's (L31). `Random.float 10 0` equals `Random.float 0 10` here (the last
value `True`); Elm prints `False` because it returns a number outside the bounds (L32).

## 4.8 Limits

- **Regex step budget (L48).** A badly written pattern can take practically for ever. One regex search stops after
  400,000,000 steps, or when its backtracking stack (the list of places it may return to and try again) passes 2^25
  entries (about 800 MB). The program then ends with a message and exit code 1, as it does after `Debug.todo`. Elm has no
  limit and would run for a very long time.

<!-- guide: d-regex-budget/Main.fmn -->
```elm
        rx =
            Maybe.withDefault Regex.never (Regex.fromString "(a*)*b")
    in
    Debug.log "contains" (Regex.contains rx (String.repeat 40 "a" ++ "c")) |> always ()
```

<!-- guide-out: d-regex-budget stderr -->
```text
Firmiana: a regular expression exceeded its step budget
```

  The program prints nothing else. Rewrite the pattern (`a*b` instead of `(a*)*b`) or shorten the text. `FMN_RE_BUDGET` and `FMN_RE_MAX_STACK` are fixed constants of the runtime,
  not options.
- **Stack.** The **stack** is the memory that holds the calls not yet finished. `main` runs on a thread with a 1 GB stack
  (address space only, not memory in use: `-DFMN_STACK_MB=n` changes it; `-DFMN_NO_BIG_STACK` runs on the process stack).
  Deep recursion (a function that calls itself and still has work to do afterwards) that would overflow in Elm's
  JavaScript works. Beyond the stack the program writes `This program ran out of stack, most likely because a function
  calls itself too deeply (recursion that is not a tail call).` to stderr and ends with exit code 1. A WebAssembly program
  has the stack that its host gives it, which is much smaller: under `wasmtime` with its default settings a recursion about
  16,000 calls deep stopped with `wasm trap: call stack exhausted` and exit code 134. A function that calls itself as its
  very last step becomes a loop.
- **JSON nesting** 1,000,000 levels (L41), **Regex** see above, **`Int`** 64 bit.
- **Equality of functions** crashes at run time, as in Elm: "Trying to use `(==)` on functions.".
- **Memory** is reference counted: the program counts how many places hold a value, and frees it when the last one goes
  away. Cycles (values that point back to themselves) cannot be built (as in Elm); there is no collector. When the system
  gives the program no more memory, it ends with the message `Firmiana: out of memory` and exit code 1.
- **elm/http** works in WASM pages (with XMLHttpRequest, as Elm); where a host has no XMLHttpRequest the page uses `fetch`,
  which cannot report upload progress, so `Http.track` gets no `Sending` events there. (`XMLHttpRequest` and `fetch` are the
  two ways a browser offers to make a request.) Native executables refuse elm/http for now.
- **elm/file** works in WASM pages; native executables refuse it (read and write files there with `FileSystem`). A `File`
  that `Decode.value` keeps from an event is a JSON object whose only key is `"\u0000f"` (Elm keeps the File object itself),
  so `Json.Encode.encode` of it differs; a File cannot go through a port. A read that fails gives `""` (Elm: `null`), and a
  selection's `change` without files is not answered.
- **A polymorphic value used at two types is made once for each type (C and WebAssembly).** A **polymorphic** value is one
  that can be used at more than one type, such as an empty list:

<!-- guide: x-once-fn/Main.fmn -->
```elm
        p =
            ( \x -> x + n, [] )

        a : ( Int -> Int, List Int )
        a =
            p

        b : ( Int -> Int, List String )
        b =
            p
```

<!-- guide-out: x-once-fn stderr -->
```text
Trying to use `(==)` on functions.
```

  Elm 0.19.3 prints `same function: True` for the same program (`Tuple.first a == Tuple.first b`). Elm evaluates the right
  hand side of a definition once and shares the result. The C and WebAssembly builds make one instance (copy) per type the
  value is used at and evaluate each of them. A `Debug.log` in the definition still prints once, as in Elm. Two uses of one
  value then hold two copies, and `==` on a function inside it, which is `True` in Elm (the same function object), stops the
  program with "Trying to use `(==)` on functions" here. A `.elm` file built to JavaScript is not affected.
- **The same sharing decides `==` on a list with NaN (C and WebAssembly).**

<!-- guide: x-once-nan/Main.fmn -->
```elm
        p =
            ( [], [ toFloat k / toFloat k ] )

        a : ( List Int, List Float )
        a =
            p

        b : ( List String, List Float )
        b =
            p
```

<!-- guide-out: x-once-nan -->
```text
same nan list: False
```

  Elm 0.19.3 prints `same nan list: True`. In Elm `a` and `b` hold one list, and `==` on the same object is `True` even
  though `NaN /= NaN`; with two instances the lists are two objects, so the comparison runs and gives `False`. This is a
  silent difference in the result, with no error. Both differences come from the same cause; a value that is not
  polymorphic, or that is used at one type, behaves as in Elm.
- **`Debug.log` in the arguments of a record alias constructor (C and WebAssembly).** With
  `type alias Person = { name : String, age : Int }`, the arguments of `Person (log 1) (log 2)` print in the order of the
  record's fields, shorter names first and then alphabetically (here the age, then the name), where Elm prints from left to
  right. The value is the same, and JavaScript output is not affected. All other expressions (literals, updates, calls,
  tuples, lists, custom types) print in Elm's order.
- **`==` on a record or a custom type value that holds NaN (C and WebAssembly).**

<!-- guide: x-nan-identity/Main.fmn -->
```elm
        unique =
            Unique (zero / zero)

        record =
            { x = zero / zero }

        list =
            [ zero / zero ]
    in
    ( unique == unique, record == record, list == list )
```

<!-- guide-out: x-nan-identity -->
```text
same value: (False,False,True)
```

  Elm 0.19.3 prints:

<!-- guide-out: x-nan-identity elm -->
```text
same value: (True,True,True)
```

  Elm's `==` first asks whether both sides are the same JavaScript object, so a value compares equal to itself even when a
  field is NaN. Firmiana compares the fields, and `NaN /= NaN`, so the same value compares unequal to itself. A list
  compares as in Elm here. This is a silent difference in the result, with no error.
- **`x == 0` when `x` is NaN.**

<!-- guide: x-nan-zero/Main.fmn -->
```elm
isZero : Float -> Bool
isZero x =
    x == 0
```

  For a NaN this gives `False` in C and WebAssembly output, and `True` in JavaScript output, as in Elm:

<!-- guide-out: x-nan-zero -->
```text
isNaN, isZero: (True,False)
```

  Elm 0.19.3 prints:

<!-- guide-out: x-nan-zero elm -->
```text
isNaN, isZero: (True,True)
```

  Test with `isNaN` when it matters.
- **A `case` or an `if` that chooses the program on the way to `main` (C and WebAssembly, for now).** `main` may reach
  `Browser.sandbox`, `element`, `document` or `application` through function calls and `let`s, but not through a `case` or
  an `if` that picks one of several. With `app config = case config of Nothing -> Browser.sandbox {..}; Just s ->
  Browser.sandbox {..}` and `main = app (Just "configured")`, Elm 0.19.3's page shows `configured`; `fmn make` stops with:

```text
-- FIRMIANA: the program cannot be compiled to C yet ------------------------------

`main` reaches `Browser.sandbox` through `CaseMain.app` in a way that is not supported: main must reach it through function calls and `let`s only (no `if` or `case`
choosing it), as in
```

  Move the `case` into the program's functions (`init`, `view`, `update`), or into the record that `main` gives to one
  `Browser.sandbox`. JavaScript output (`--output=x.js` or `x.html` without `--target=wasm`) builds such a program as Elm does.
- **Flags of type `Json.Value` must be given (WebAssembly pages).** **Flags** are the values a page hands the program when
  it starts it. A browser program (`Browser.element`, `Browser.document` or `Browser.application`) whose flags are
  `Json.Value` (also `Maybe Json.Value`) does not start when the page gives no flags: Elm passes JavaScript's `undefined`
  into the value, which a Firmiana `Json.Value` cannot hold. For
  `main : Program Json.Decode.Value () ()` started without flags, Elm 0.19.3's page shows the view (`started`, and with
  `Maybe Json.Value` the flags are `Just undefined`); the Firmiana page throws from its `init`:

```text
Error: Problem with the flags given to your Elm program on initialization.

Problem with the given value:

undefined

Expecting a value: no flags were given, and Firmiana does not pass JavaScript's undefined into a Json.Value
```

  Give the flags when the page starts the program. Other flag types behave as in Elm (`{}` and `()` take any value).
- Cases that Elm 0.19.3 accepts and Firmiana rejects: a recursive group (definitions that use each other) that a bug in
  Elm's type inference lets through (one package, `mdgriffith/elm-markup 3.0.1`, in 581 packages scanned).

## 4.9 Differences and limits, short list

- `.elm` files follow Elm 0.19.3 exactly. `.fmn` files get the Firmiana features: the type name `Vector` without an import,
  `List.List`, `Lazy`, members (functions attached to a type, chapter 2), `derive`.
- Http and File are refused on native C. A WASM command needs the browser host for Http and File.
- `derive` is refused on JavaScript output. `Vector` works on JavaScript.
- `elm-explorations/markdown` is JavaScript only.
- On C and WebAssembly (4.8): a `case` or `if` that chooses the program on the way to `main` is refused; `==` on a record or
  custom type value holding NaN is `False` even for the same value (Elm: `True`); `x == 0` is `False` for a NaN (JavaScript
  output and Elm: `True`); a WebAssembly page must give flags of type `Json.Value`.
- Known rejects: one package, `mdgriffith/elm-markup 3.0.1` (4.8).
- `fmn test` is a first version: it runs the tests of a project as a native executable, or on WebAssembly with `--target=wasm` (see `fmn test --help`).
- The C foreign function interface (`extern`, calling C functions from your program) is in chapter 7; it is new and open to change.

## 4.10 Sized integers, and what is planned

The **sized types** (`import Word8 exposing (Word8)`, for example) are numbers of a fixed size: `Int8`, `Int16`, `Int32`, `Int64`, `Word8`, `Word16`, `Word32`, `Word64`,
`Float32` and `Float64` (a `Word` is a whole number without a sign; the number is the count of bits). They are available in
`.fmn` files, one module each, for C, WebAssembly and JavaScript output. Integer arithmetic wraps around, division by zero
gives 0, and a literal out of range is a compile error. A `Vector` of a sized type stores each element at its own width.

Arbitrary-precision integers (whole numbers of any size) come from the package `cmditch/elm-bigint`. Builds to C and
WebAssembly use Firmiana's own version of it in place of the package.

Planned, not implemented: `Vector` literal syntax; a hashing `Dict` (a dictionary that finds keys by a hash).

## 4.11 Elm bugs fixed in JavaScript output and in the build

Each row of the table is an open issue (a reported bug) of the Elm compiler; everything else in a JavaScript file stays byte
for byte Elm's. A "self tail call loop" is a function that repeats by calling itself as its last step, the **DOM** is the
browser's tree of page elements, and a **port** is Elm's way to send values in and out of a program.

| Elm issue | Elm 0.19.3 | Firmiana |
|---|---|---|
| #1813, #2268, #2017, #2221 | a function made inside a self tail call loop sees the variables of the last iteration: `loop (n - 1) ((\() -> n) :: list)` gives `[0,0,0]`; a continuation passed on calls itself until the stack overflows | it captures its own iteration's values, as C and WebAssembly do. Only a loop that makes such a function is written differently |
| #1450 | two ports of one name compile, and the program throws at start | JavaScript as Elm; C and WebAssembly builds refuse it (DUPLICATE PORT NAME) |
| #2163, #2324 | `--optimize --output=/dev/null` accepts `Debug` | `--optimize` refuses `Debug` whatever the output is, on every target |
| #2256 | building a `main` of a package ends in an internal error | a report (MAIN IN A PACKAGE); `--output=/dev/null` still checks the module |
| #2039 | `"</script>"` in a string ends the script of the HTML page | `</script` and `<!--` are written `<\/script`, `<\!--` in the page; the strings are the same |
| #2357 | several programs in one file each have the ports of all of them | each has the ports its own `main` reaches |
| #2366 | a `Char` literal that is half of a surrogate pair (4.4), such as `'\u{DC00}'`, is read as U+FFFD: `Char.toCode` gives 65533, and a `case` on the literal never matches | it is the character that was written: 56320. C and WebAssembly builds refuse such a literal (4.4) |
| #2149 | a link with `target="_self"` reloads a `Browser.application` instead of calling `onUrlRequest` | it calls `onUrlRequest`, as a link without a target (also in WebAssembly pages) |
| #2032, #2060, #2144, #2245 | setting a property that the DOM refuses (`type` of a `textarea`, `className` of an SVG element: they have getters only), or an attribute whose name the DOM refuses (`""`, `"a b"`), throws in the view (a `TypeError` or a `DOMException`) and the program stops | the property is set as its attribute instead (`class`, `for`, else its own name) and a refused attribute name is skipped; also in WebAssembly pages. Only a program that reaches a property or attribute setter is written differently: every `Browser` program does, through Elm's own code; a static `Html` page that sets none does not |

Two more are in how Elm draws `Html.Keyed` and `Html.Lazy` nodes (`Svg.Keyed` and `Svg.Lazy` too). Firmiana draws the view in both
cases, in JavaScript and in WebAssembly. In JavaScript only a program that uses such nodes is written differently, by one
condition or one line.

- **Two children of a keyed node with the same key.** Elm can keep an old child that the view no longer has: from the keys `a q a` to
  `r a s` its page shows `r a s a`, and a later update can change the wrong node or throw. Give each child its own key all the same:
  with a duplicate, which of the old nodes is kept is not defined.
- **A `lazy` node that becomes another element** (a `div`, then a `p`). Elm loses the new element when the node's keyed entry moves
  in the same update, and the old one stays. When the lazy node is the whole view (`view = lazy draw`), Elm's page shows the first
  such change and no later one.

In C and WebAssembly, `Html.Lazy` also skips the view function where Elm calls it again: a record or tuple is a value there, so an
argument that is a new record counts as the same when each of its fields is the same (the same number, text or object, records and
tuples inside it field by field).
