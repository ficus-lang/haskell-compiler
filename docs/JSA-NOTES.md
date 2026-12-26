# JS-a: overlay selection for JavaScript, sized integers up to 32 bits (notes)

28 Nov 2026, branch feat/jsa from ficcus 9c51d76d. Design: docs/JS-FEATURES-DESIGN.md sections 3, 4, 5, 7 (decisions Q1 to Q7).

## What was built

- **`Firmiana.JsOverlay`**: one row per JavaScript overlay module: file, source, marker constructor, runtime file, the globals emitted
  before it, and the kernel table (definition name, with a member as `Type$$member`, to a `Runtime` JS expression or an `Alias` of
  another global). Rows: `Concurrent` (the T1a-2 redirect, unchanged output), `Int8`, `Int16`, `Int32`, `Word8`, `Word16`, `Word32`,
  `Float32` (runtime/fmn_sized.js), `Float64` (Elm only, no kernels). `Int64`, `Word64` and `Bitwise64` are slice JS-b.
- **Make.writeJsOverlays** writes all rows to `elm-stuff/firmiana-overlay-js/` (not roots); **Generate.JavaScript.jsKernelOf** /
  `addJsKernel` replace `concKernelOf` / `addConcKernel`: a redirect needs the module's marker in the graph; a runtime file shared by
  several rows is emitted once (the markers of all rows that share it go into `seen`).
- **Generate.checkForConstraints** skips the overlay module's own nodes (marker present): `zero = 0` is a literal at the sized type.
- **The import hint** for a sized module not found now names only `Int64` and `Word64`.
- **runtime/fmn_sized.js**: numbers, normalized after every operation (`<< / >>`, `&`, `| 0`, `>>> 0`; `*` by `Math.imul`); member
  `compare` is an alias of `Basics.compare`. Float32: `Math.fround`; the printer ports `fmn_sz_fmt_f32` (p + 1 = 1..9 digits, d, d-1,
  d+1). Two exactness points: `toExponential` rounds a tie up while glibc's `%.*e` rounds it to even (2^-12 printed `...063` before
  the fix), so an exact tie with odd d takes d - 1; and a read back through `Number` then `Math.fround` rounds twice, so a double that
  lies exactly halfway between two floats is resolved against the exact decimal (BigInt). Checked against sizedmodel.py on 200,000
  random bit patterns: 0 differ.

## Bug found on C (fixed here)

A member called by its qualified name (`Word8.add a b`, the global `Word8$$add`) ran the overlay's placeholder body (`add a _ = a`)
on C: `Word8.add 200 100` printed `200`. `Sized.moduleFunctionOp` now maps `Type$$member` to the member's kernel (`eq` excluded, it is
structural). Operators and calls through `has` were not affected (they go through `memberOp`).

## Tests

- `firmiana-tests/jsc/run.py --elm BIN`: each case built to `.js` and `.c`, node (effects2/ref/run.js) against the binary; statuses SAME,
  DIFF, KNOWN, JS-REFUSED, C-REFUSED; the KNOWN list keyed by case. Cases: `fuzz-1..40` (sized/fuzz.py with `MEMBERS = True`:
  members by name, literals through `fromInt`, `Int` below 2^53; types Int8..Word32, Float32; C also checked against the model),
  `f32print-1..4` (1,500 values each: specials, every power of two, random bit patterns), `edge`, `known-debug-float32`.
  Result: 46 cases, 45 same, 1 known.
- **KNOWN**: `Debug.toString` of a `Float32` prints the double on JavaScript (`0.10000000149011612`), the float on C (`0.1`); the
  printer needs the type (slice JS-d). Operators, `compare`/`max` and literals at a sized type in user code are still refused on
  JavaScript (NOT AVAILABLE IN JAVASCRIPT YET, "operators on custom types") until JS-d; checked by hand.
- `firmiana-tests/jsc/identity.sh BIN`: jsid fixtures and corpus app entries, dev and `--optimize`, byte identical against elm0193 and
  elmficR1 (28 + 7 each).
- gates.sh steps `jsc` and `jsc-identity`. The sized fuzz's default programs are unchanged (byte compared for seed 3).
