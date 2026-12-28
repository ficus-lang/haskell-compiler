# UTF8: the module Utf8 (bench request 16)

Branch `feat/utf8` from `fix/post56` f64d0a7d5.

    module Utf8 exposing (decode, encode)
    encode : String -> Vector Word8
    decode : Vector Word8 -> Result Int String

`.fmn` modules only (a `.elm` import is MODULE NOT FOUND, as for `Cli`); a module `Utf8` of the project or of a package wins.

## Half characters (lone surrogates) in a String today

**In C and WebAssembly a String never holds one.** Every way in gives U+FFFD (the bytes `EF BF BD`) or refuses:

| source | result in C and WebAssembly |
|---|---|
| a surrogate literal, in a `.fmn` or a `.elm` module | refused: every build to C has `Flags.firmianaChecks` on |
| `Char.fromCode 0xD800` | U+FFFD (L9) |
| a slice that cuts a character (`slice`, `left`, `right`, `dropLeft`, `dropRight`) | U+FFFD (STR-2) |
| JSON, ports, flags, files, stdin, arguments, environment, file names, FFI, `Bytes.Decode.string` | U+FFFD or refused |
| the same expressions folded at compile time | U+FFFD |

JavaScript is UTF-16: a slice that cuts a character, `split ""`, `Char.fromCode 0xD800` and a surrogate literal of a `.elm` module all
give a real lone surrogate there. `TextEncoder` writes it as U+FFFD.

So `encode` in C is a plain copy with nothing to search for, and the results equal JavaScript's. If a way to put half a character into
a C String is ever added, `encode` would copy its three bytes `ED xx xx`; the gate step's half character cases are where to add it.

**Two differences of C and JavaScript that `encode` shows but does not make** (STR-2, not changed here): two halves that are appended
again are one character in JavaScript (4 bytes) and two U+FFFD in C (6 bytes); `String.split ""` of an emoji gives the whole character
in C and two halves in JavaScript.

## How it is built

- `overlay/Utf8.fmn`: `encode`, and `decode` on two kernels: `scan` (the number of UTF-16 units, or `-1 - offset`) and `fromScanned`.
  The `Result` is built by Firmiana code, so the runtime knows no layout of it.
- `compiler/src/Firmiana/Mono/Utf8.hs`: the kernels `elm/core:Utf8.*`. The redirect needs the marker `fmnUtf8Builtin`, so a module
  `Utf8` of the project is left alone.
- `runtime/fmn_utf8.h`, `runtime/fmn_utf8.js` (row `Utf8` of `Firmiana.JsOverlay`; `PublishGuard` takes its module list from that table).
- The self-hosted compiler embeds the three files by the same `embedFiles` splices (T5.Embedded); the playground has no list of its own.

**Ownership:** every kernel BORROWS its arguments: the signature `b` of the compiler's kernel table (`Firmiana.Mono.Kernel.kernelSig`;
`s` for the scalar of `fromScanned`). Neither function stores an argument or returns one, so nothing is gained by consuming.

**Cost in C:** `decode` is one walk (validation and unit count together, ASCII 16 bytes at a time), one allocation, one `memcpy`.
`encode` is one allocation and one `memcpy`.

The C names are `fmn_utf_*`: the searches that pick the runtime files read a digest of the C in which every number is `0`
(`CGen.Pieces`), so a search for a name with a digit finds nothing.

**Sizes:** checked with `fmn_size` before the allocation, with 7 bytes to spare for the rounding (as fix/alloc1), so it holds with and
without that branch.

**Offsets:** `decode`'s rule is that of `fmn_ffi_utf8_bad` (`Io.InvalidUtf8`). The validator is its own function, because
`runtime/fmn_ffi_impl.h` cannot be taken without the FFI runtime; the gate step compares both rules with Python's.

## Limits

- A project with a module `Vector` of its own cannot use `Utf8` (its `Vector` is not the built-in one), as for `Vector.Words`.
- JavaScript: a `Vector Word8` of the kind `any` (made by polymorphic code) is copied to a `Uint8Array` first.

## Tests and measurements

Gate step `utf8` (`firmiana-tests/utf8/run.py`): 2567 byte cases, 609 texts, 98 long cases and the half character cases, on C (gcc,
clang, tcc, ASan+UBSan with 0 live objects, with and without `--rc`), WebAssembly and JavaScript; 21 of 21.

User instructions per byte on 10 MB (`firmiana-tests/utf8/measure/measure.py`, the runtime functions called from C, allocation
included, 27 December 2026):

| text | memcpy | decode, gcc | decode, clang | encode |
|---|---|---|---|---|
| ASCII | 0.047 | 0.80 | 0.80 | 0.047 |
| mixed, 1 to 4 bytes a character | 0.047 | 7.1 | 9.3 | 0.047 |
| Korean, mostly 3 bytes a character | 0.047 | 10.2 | 13.4 | 0.047 |

`decode` is almost all validation (its copy is the 0.047). The ASCII run is taken 16 bytes at a time; multi byte sequences one by one.
Instructions, not time: no cycles were measured.
