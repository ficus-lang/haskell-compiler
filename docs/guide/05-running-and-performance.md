# 5. Building, running, memory and speed

The timings of 5.5 were measured on 14 to 17 November 2026 with an earlier build, on an AMD Ryzen 7 7840HS, gcc 16.2.1, a
quiet machine, median of 5 whole-process runs.

## 5.1 Build and run

Chapter 1 shows the usual commands. `fmn make --optimize --output=main` writes the C and compiles it for you. Without `--optimize` you get a
development build, which is made faster and runs several times slower; everything in this chapter is about production builds. To compile it yourself:
the compiler writes one C99 file that contains the whole runtime.

```sh
fmn make src/Main.fmn --output=main.c
gcc -std=c99 -O2 -ffp-contract=off main.c -o main -lm
./main
```

- **Use `-ffp-contract=off`.** Without it a C compiler may fuse `a * b + c` into one instruction (FMA) on some CPUs and a
  `Float` result then differs from Elm's in the last digit. Float printing equals JavaScript's `toString`.
- `-std=c99 -O2` is the tested setting. `-O3` and clang were measured and are no consistent gain (within 10 % either way,
  nbody under clang is 1.7 times slower). clang works; with sanitizers it needs `-fuse-ld=bfd`. `-lm` is needed; on a glibc older
  than 2.34 add `-lpthread` (the program runs `main` on a big-stack thread).

## 5.2 What you can set

Compiler flags (`fmn make`): **`--rc`** (reference counting, the default, so the flag changes nothing) and **`--no-rc`**
(no counting, 5.3) with `--output=x.c`. **`--dev`** writes the C of a development build.

Build options of the generated C (all optional; names are provisional and may be renamed):

| option | what it does |
|---|---|
| `-DFMN_STATS` | print one line of counters on stderr at exit (allocations, live and peak objects, in-place updates, copies, `vec_copy`; chapter 3); with counting, a nonzero exit status if objects are still live |
| `-DFMN_CHECK` | runtime checks: index of a vector read, count overflow |
| `-DFMN_NO_POOL` | plain `malloc`/`free` instead of the size-class pool; use it with valgrind and AddressSanitizer |
| `-DFMN_STACK_MB=n` | stack of the program thread in MB (default 1024; reserved address space, pages are used on demand) |
| `-DFMN_NO_BIG_STACK` | run `main` on the ordinary process stack; also what happens if the thread cannot be created, for example under a small `ulimit -v` |
| `-DFMN_JSON_MAX_DEPTH=n` | nesting limit of `elm/json` (default 1,000,000; 2000 without the big stack) |

Environment of the running program: `FMN_WARN_COPY=1` (the first copy of a shared vector prints a line, chapter 3).
Sanitizer build: `gcc -std=c99 -O1 -g -fsanitize=address,undefined -fno-sanitize-recover=undefined -DFMN_NO_POOL -DFMN_STATS main.c -o main -lm`;
a leak, a use after free or an undefined operation stops the program with a report.

## 5.3 `--no-rc` as an oracle

`--no-rc` compiles the same program without reference counts: nothing is ever freed and every vector update copies.
The output must be byte-identical to the counted build, so it is a test of the counting: a counted program that prints
something else, crashes or leaves objects alive shows a compiler bug, not a program bug (please report it). Use it on
**small** programs only: a `push` loop is quadratic and the memory grows without bound. Always cap it (`ulimit -v`).

## 5.4 Memory

- **Reference counting.** Every heap value has an 8-byte header `{count, tag, pointer count, size class}`. A value is freed when its
  last holder goes away, at once, not at a later collection. A program ends with 0 live objects (`FMN_STATS` checks it). There is
  no cycle collector and no tracing; cycles cannot be built (as in Elm). Counts are not atomic: one thread runs the Firmiana code.
- **What is heap and what is not.** Records and tuples are C structs with value semantics (no allocation for a record that
  stays in a function); inside a list cell, a custom type or a closure they are stored inline. Custom types, lists, strings,
  closures and vectors are heap objects. `Bool` and `Order` and constructors without fields are plain numbers or shared constants.
- **The pool.** Objects come from per-size free lists, so allocating and freeing is a few instructions. The hand-written C of the
  benchmarks with glibc `malloc` instead is 3 times slower on the allocation-heavy `bintree` (518 ms against 157 ms).
- **Arrays.** `Vector Int` is 8 bytes per element (`Vector Char` 4, `Bool` 1) plus a 40-byte header; a million `Int`s are 8 MB.
  The Elm `Array` costs more per element (boxed words in a tree). A byte buffer as `Vector Int` costs 8 bytes per byte (the P1 JSON benchmark peaks at
  640 MB for that reason; a `Vector Word8` stores one byte per element).
- **Peak against hand C.** On the Hamming benchmark (10^8) the Firmiana program uses 31 MB, hand-written C 26 MB, Rust 26 MB (5.5).
  Run with `-DFMN_STATS` to see the peak number of live objects of your own program.
- **Stack.** 1 GB reserved (not used) so that a non-tail recursion such as a hand-written fold over a long list works.
  If the thread cannot be created (for example under a `ulimit -v` below the stack size) the program silently runs on the ordinary
  process stack, typically 8 MB: build with `-DFMN_STACK_MB=64` for such a limit.

## 5.5 What is fast and what is not

Rule of thumb from the measurements: Firmiana C is close to hand-written C for programs that build and take apart persistent
values (lists, trees, `Dict`, closures, heaps), and close to hand-written C and safe Rust for loops over a `Vector`.
It is slower where the Elm code uses `Array`, and where Rust or C can mutate a record in place.

**Vector programs, measured for this guide** (ms per run of the whole process; the work is done once by every version;
answers of all versions agree):

| program | `Array` version | `Vector` version | best hand C | safe Rust O3 | Array / Vector | Vector / hand C | Vector / Rust |
|---|---|---|---|---|---|---|---|
| nbody | 268.2 | **165.9** | 157.6 | 47.1 | 1.6 | 1.05 | 3.5 |
| fannkuch (10) | 736.9 | **214.9** | 153.8 | 118.5 | 3.4 | 1.40 | 1.8 |
| spectral | 38.5 | **13.8** | 12.5 | 13.9 | 2.8 | 1.10 | 0.99 |
| sieve (1 MB) | 322.6 | **29.0** | 24.8 plain, 9.0 unrolled | 13.9 | 11.1 | 1.17 (3.2 against unrolled) | 2.1 |
| hamvec (1000 reps) | 171.7 | **29.3** | 29.4 | 27.3 | 5.9 | 1.00 | 1.07 |

(Firmiana: `--rc`, gcc -O2 -ffp-contract=off. Hand C: best of gcc and clang at -O2
and -O3. The sieve has one byte per flag in C and Rust and 8 bytes in a `Vector Int`.)

The `Vector` programs are 1.6 to 11 times faster than the `Array` programs and within 1.0 to 1.4 of hand-written C except for the sieve against its unrolled version. Against safe Rust the
gap is 1.0 to 2.1, and 3.5 on nbody (records in a `Vector` are updated with boxed closure calls, where Rust mutates a `Copy` struct).
Older `Array` measurements (14 Nov) put the `Array` versions 2.9 to 26 times behind Rust.
If speed matters in a C build, use `Vector`.

**Hamming numbers, the n-th (10^8)** (a three-pointer merge over a growing and trimmed `Vector`):

| 10^8 | Firmiana `Vector` (gcc -O2) | best hand C (gcc -O2) | safe Rust O3 |
|---|---|---|---|
| time, ms | 629.5 | 511.7 | 631.7 |
| max resident memory, MB | 31.1 | 25.8 | 26.4 |
| Firmiana / this | 1.00 | 1.23 | 1.00 |

**Persistent-structure programs** (14 Nov, Firmiana gcc -O2; time of
Firmiana divided by the best hand-written C, and by safe Rust O3):

| program | style | Firmiana / best hand C | Firmiana / Rust |
|---|---|---|---|
| bintree | allocation of trees | 1.20 | 0.27 (Rust `Box` with glibc `malloc` is 3.7 times slower; with an arena Rust is 0.8) |
| mandel | records, `Float` loops | 1.10 | 1.24 |
| wordfreq | `Dict` of words | 1.32 | 2.8 (Rust `BTreeMap` on borrowed slices; 2.4 with owned strings) |
| hamheap | persistent heap | 1.33 | 0.75 |
| sievepq | heap and a stream of closures | 1.28 | 0.64 |
| sievestream | closures | 1.42 | 0.44 |

How to read it: within 1.1 to 1.4 of the best hand C everywhere except the flat-array loops, where `Array` is far behind and
`Vector` closes most of the gap. Rust beats the persistent programs only by changing the algorithm (arena instead of per-node
allocation, in-place `BinaryHeap`).

**What is slow, and what to do:**

1. **`Array` in a hot loop.** Use `Vector` (`.fmn` files).
2. **A shared `Vector` updated in a loop.** Every update copies the whole vector: look at `vec_copy` in `FMN_STATS` (chapter 3).
3. **`Vector` of records with `String` or `List` fields** needs reference counts on every copy of an element; the remaining gap on nbody is mostly
   allocation of boxed records and closure calls of `foldl` (3.5 times Rust).
4. **Byte buffers as `Vector Int`**: 8 times the memory of a byte array; use `Vector Word8`.
5. **Indexing into long non-ASCII strings.** ASCII text is O(1); other text uses a scan or an offset cache (FIX2), so repeated random
   access into a very long non-ASCII string is slower than into ASCII.
6. **A regex with catastrophic backtracking** aborts at the step budget (chapter 4) instead of running for hours.

## 5.6 Lazy

`import Lazy` (`.fmn` modules) gives `Lazy a`, a value computed at most once: `makeLazy : (() -> a) -> Lazy a` and
`lazyValue : Lazy a -> a`.

Use `Lazy` for values that are costly to compute (milliseconds) and may go unused or be read more than once: reading 10 of 50
two-millisecond Vectors from a lazy list ran 4.5 times faster than computing all 50 (C). Avoid it for cheap elements read once:
a lazy stream of Ints took 4 times as long as a loop on C, 7 times on WASM and 60 times on JavaScript; there a plain function
`() -> a`, a loop or a Vector is better. Do not hold a stream's head: a stream defined at top level is kept for the whole run (a
million elements: 48 MB instead of 2 MB on C); build it inside a function. On JavaScript, a stream passed into a loop is kept; create it inside the loop.

Measured on an AMD Ryzen 7 7840HS, gcc -O2, WASM under wasmtime 29, JavaScript under node 21.5 (dev build, without `--optimize`).
Each figure is the median of 5 whole-process runs, with process start; memory is peak resident size. The JavaScript figures
were measured before tail-call loops of programs with `Lazy` were changed to free the cells they have passed.

| sum of 10^6 Fibonacci terms (modulo a prime) | C | WASM | JavaScript |
|---|---|---|---|
| empty program | 2.4 ms, 2.3 MB | 6.3 ms, 17.9 MB | 21.9 ms, 43.2 MB |
| tail-recursive loop | 5.3 ms, 2.3 MB | 10.1 ms, 18.1 MB | 26.6 ms, 47.5 MB |
| `Vector` (push, foldl) | 11.4 ms, 9.7 MB | 19.1 ms, 33.4 MB | 87.8 ms, 102 MB |
| lazy list, head not held | 15.0 ms, 2.3 MB | 33.6 ms, 18.2 MB | 307 ms, 236 MB |
| `List` (build, reverse, foldl) | 36.4 ms, 48.1 MB | 43.2 ms, 63.6 MB | 184 ms, 158 MB |

The ratios against the loop (4.3, 7 and 60) subtract the empty program.

| 50 Vectors of 20000 `Int`, about 2 ms each | C | WASM | JavaScript |
|---|---|---|---|
| lazy list, first 10 read | 24.0 ms, 2.5 MB | 33.9 ms, 18.0 MB | 58.6 ms, 51.1 MB |
| lazy list, the same 10 read twice | 24.3 ms, 3.6 MB | 34.2 ms, 19.4 MB | 59.2 ms, 50.9 MB |
| all 50 computed eagerly, 10 read | 107.8 ms, 9.7 MB | 139.4 ms, 25.5 MB | 172.5 ms, 57.5 MB |

| Fibonacci stream consumed to element 10^6 | C | WASM | JavaScript |
|---|---|---|---|
| top-level value (head held) | 32.3 ms, 48.2 MB | 51.0 ms, 64.0 MB | 319 ms, 236 MB |
| built inside a function | 15.5 ms, 2.3 MB | 33.0 ms, 18.2 MB | 309 ms, 236 MB |

In a lazy list built as `Cons a (Lazy (LazyList a))` only the tail is lazy: the head of a cell is computed when the cell is made.
To skip elements, store `Lazy` elements.

## 5.7 Iter, Stream and LList

Three ways to write a sequence that is not a `List`, all importable in `.fmn` modules (`import Iter`, `import LList`; `1 .. n` is
`Iter.range 1 n` and needs no import):

| | recomputes per traversal | keeps the elements | fuses into a loop | one type for any origin |
|---|---|---|---|---|
| `Iter s a` | yes | no | yes | no (`s` is in the type) |
| `Stream a` (`Iter.toStream`) | yes | no | not expected | yes |
| `LList a` (`LList.fromIter`) | no: computed once | while a cell is held | no | yes |

An `Iter` is a recipe: a first state and a step. Pipelines of `map`, `filter`, `take`, ... over it compile to one loop, and
`Iter.toVector` of a counted range allocates once. Keep pipelines as `Iter`; convert to a `Stream` only where the state type must
not show (iterators in a `List` or a record, the branches of an `if`). `Iter.fromStream` converts back.

**Ranges.** `a .. b` is `Iter.range a b`, both ends included. `a .. step .. b` is `Iter.rangeBy a b step`; the step is the difference
from one element to the next, not the second element:

<!-- guide: p-steps/Main.fmn -->
```elm
evens : Int -> Int
evens n =
    0 .. 2 .. n - 1 |> Iter.sum


report : () -> ()
report () =
    List.foldl (\_ u -> u)
        ()
        [ show "up" (0 .. 5 .. 20 |> Iter.toList)
        , show "down" (10 .. -3 .. 1 |> Iter.toList)
        , show "evens" (evens 10)
        , show "zero step" (1 .. 0 .. 5 |> Iter.toList)
        ]
```

<!-- guide-out: p-steps -->
```text
up: [0,5,10,15,20]
down: [10,7,4,1]
evens: 20
zero step: []
```

`..` binds looser than `+` and `-` and tighter than `|>`, so neither form needs parentheses there. Write a space before a negative step
(`10 .. -3 .. 1`: `..-` would be read as one operator). Four parts are an error, and so is a range directly in a list, `[a .. b]`.
At `Int` and the sized integers both forms are counted loops: the number of elements is computed once, the end is never passed (no
wrap at `Word8.maxValue`), and the step is only added. A loop over such a range that reads or sets a vector at the element, or at the
element plus a literal, tests the bounds once before it starts, when the step is a literal and the vector keeps its length (`get`,
`set`, `update`, `swap`; not `push`); if an index would be outside, it runs with a test per access, and so does a loop that calls a
function it was given. A `Float` range computes element `i` as `a + i * step`, so rounding errors do not add up.

An `LList` is a `Lazy` list, `Cons a (Lazy (LList a))`: `LList.fromIter it` runs the steps only as far as the list is read, each
step once, and any number of readers share the cells; `LList.toIter` is its iterator (`take n` forces at most `n` tails). Use it
for an infinite or costly source read piecemeal or more than once; the cost per element is that of `Lazy` (section 5.6), so
for cheap elements read once an `Iter` is better. As with `Lazy`, build a long list inside a function and do not hold its head.

## 5.8 WebAssembly pages: size

A page (`--output=NAME.mjs`, a WebAssembly `NAME.html`, a `.gui` with `--target=wasm`) is built for both size and speed.
Two things make it smaller:

- **`--small`** gives the smallest page: clang `-Oz`, and every allocation is a function call. Use it when the download
  matters more than speed, as for a page that mostly waits for the user. Code that allocates much runs slower: about 1.1
  times on average over the benchmarks, 1.7 times on the worst of them (binary trees).
- **`wasm-opt`** of [binaryen](https://github.com/WebAssembly/binaryen) is optional. When `FIRMIANA_WASM_OPT` names one, or
  one is on `PATH`, fmn runs it on the page and prints which; it costs no speed.

Gzipped `.wasm` of the Firmiana website, a large page with a Markdown parser and a syntax highlighter:

| | without `wasm-opt` | with `wasm-opt` |
|---|--:|--:|
| default | 376 KB | 340 KB |
| `--small` | 290 KB | 267 KB |

The JavaScript file beside the module adds 15 KB. A `--debug` build, a command line program (`NAME.wasm`) and a native
executable are not built this way, and `--small` does not change them.
