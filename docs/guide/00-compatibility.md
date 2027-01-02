# 0. How compatible is Firmiana with Elm?

Firmiana compiles programs written for Elm 0.19.3. Its JavaScript output is Elm's own, apart from fixes of Elm bugs
([4.11](04-differences-from-elm.md#411-elm-bugs-fixed-in-javascript-output-and-in-the-build)). Native
programs and WebAssembly give Elm's results, apart from the differences in 0.2 and 0.3.

**If your `elm.json` says 0.19.1**, both Firmiana and Elm 0.19.3 refuse the project ("ELM VERSION MISMATCH"). Change this
one line of an application's `elm.json` by hand:

```json
"elm-version": "0.19.3",
```

A package gives a range there (`"0.19.0 <= v < 0.20.0"`) and needs no change.

## 0.1 Four measures

Measured on 2 January 2027, on Linux. In published packages, applications, elm-lang.org and the Elm guide we found 1545
programs. Elm 0.19.3 builds 1028 of them: 372 projects cannot be set up, mostly because their packages no longer resolve,
and 145 programs have a compile error. We compared Firmiana's build of the 1028 with Elm's:

| Output | Compared | Result |
|---|---|---|
| JavaScript | 1028 | 1026 build. 44 files are byte for byte Elm's. 982 differ only by the fixes listed in 4.11; we also ran 661 of these, with the same result as Elm's |
| WebAssembly pages | 674 | 649 draw the same pages as Elm's |
| Native | 675 | 121 console and static programs print what Elm's build shows. 535 desktop apps build; we did not run them. 19 differ or do not build |
| Accept or reject | 1175 | 1173 are the same, 2 are different |

**Left out** on WebAssembly and native: 353 programs that use ports, `elm/http` or a package with JavaScript of its own,
such as WebGL. On WebAssembly one more, whose page needs JavaScript from its host.

**Why the rest differ**, each program counted once:

- 16 do not build. In 10, a `case` chooses the program for `main` (0.3); 4 use a package with half a character in a literal
  (0.2); 2 need `mdgriffith/elm-markup` 3.0.1, and these are the 2 that do not build to JavaScript either.
- 9 behave differently in a way that 0.2 or 0.3 lists.
- 2 differ in the last digit of a `Float`, as versions of the JavaScript engine do too (4.2).

**Accept or reject** is a separate test: 580 packages, each compiled and documented, and 5 applications in 3 modes. 11 of
the 1173 are JavaScript files that differ only by the fixes of 4.11. The 2 are one package, `the-sett/salix-aws-spec`,
which needs `elm-markup` 3.0.1.

**Not tested:** real browsers (the pages ran in jsdom, a simulated browser, with one short script of clicks and keys),
other input, Windows and macOS. Where an `elm.json` asked for an older 0.19, we changed it to 0.19.3 for both compilers.
The scripts are in [firmiana-tools/compat-measure](https://github.com/firmiana-lang/haskell-compiler/tree/firmiana/firmiana-tools/compat-measure).

## 0.2 Decided deviations (C backend only)

The C backend makes native programs and WebAssembly. JavaScript output keeps Elm's behaviour in all of these. These
matter most; 4.6 has the full list, L0 to L48.

| What | What to do |
|---|---|
| `Int` has 64 bits and wraps; a literal above 2^63-1 is an error | hashes that need Elm's rounding above 2^53: use `Float` or `Bitwise` |
| `modBy 0` and `remainderBy 0` give 0; so does rounding NaN; `2 ^ -1` is 0 (L1, L2, L4) | test for 0 and `isNaN` first; use `Float` for `^` |
| Half an emoji is U+FFFD: joining the halves does not restore it; in a literal it is an error (L9, L11) | do not cut inside a character |
| `logBase 10 1000` is 3, `String.toInt` is exact, strings compare by code point (L5, L14, L12) | nothing |
| `==` on decoders that hold a list, tuple, record or `Maybe` is `False` (L37) | do not compare decoders |
| A regular expression stops the program after a fixed number of steps (L48) | write `a*b`, not `(a*)*b` |

Kept, because packages rely on it: the order of NaN, 32 bit `Bitwise`, the numbers of `elm/random`, the order of JSON keys.

## 0.3 Known limits of the C backend

`fmn make` writes native programs, desktop apps (`x.gui`), Windows programs, WebAssembly and C. The limits (details in 4.8):

- Native programs refuse `elm/http` and `elm/file`. Build a WebAssembly page or a desktop app instead.
- `elm-explorations/markdown` and WebGL work only in JavaScript.
- WebAssembly programs cannot read stdin, and their stack is much smaller than the 1 GB of a native program.
- `main` cannot choose between browser programs with `case` or `if`.
- A WebAssembly page must be given flags of type `Json.Value`.
- A function that calls itself at an ever larger type is refused if it uses `comparable` or `==`.

Some differences give no message:

- `==` on a record or custom type that holds NaN is `False`, even for the same value; `x == 0` is `False` for NaN.
- `Debug.log` in the arguments of a record alias constructor prints in the order of the fields.
- A polymorphic value used at two types is made once for each: `==` on a list with NaN in it changes, and `==` on a
  function in it stops the program.

On every output, `mdgriffith/elm-markup` 3.0.1 is refused: Elm accepts its type error because of a bug.

## 0.4 What Firmiana adds

All optional, mostly for `.fmn` files; the numbers are chapters:

- native programs without a garbage collector, command line programs (6), calls to C (7);
- attached functions and `derive` (2), `Vector` (3), sized integers, `Bitwise64`, bit operators, `Utf8` (4);
- ranges, `Iter`, `Stream`, `LList`, `Lazy`, and `fmn test` with tests in comments (5);
- `Concurrent`: processes, on several threads in native programs (8);
- `1_000_000`, `-1 ->` patterns, `[a]` for `List a`.
