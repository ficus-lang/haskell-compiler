# 5. Building, running, memory and speed

```sh
fmn make src/Hello.fmn --optimize --output=hello
./hello
```

These two lines build a fast native program and run it, with the `src/Hello.fmn` of chapter 1. The `src/Main.fmn` that
`fmn init` writes is a browser program: built this way it prints nothing, so open its `index.html` instead (chapter 1). In
the rest of this chapter, `src/Main.fmn` stands for a program of your own. This chapter says what you can change about that, how the
program uses memory, and what is fast and what is slow.

The timings of 5.4 and 5.5 were measured on 14 to 17 November 2026 with an earlier build, on an AMD Ryzen 7 7840HS, gcc 16.2.1, a
quiet machine, median of 5 runs, each timing the whole program from start to end.

## 5.1 Build and run

Chapter 1 shows the usual commands. `fmn make --optimize --output=main` writes C source code and compiles it for you.
Without `--optimize` you get a **development build**, which is made faster and runs several times slower; everything in this
chapter is about **production builds** (those made with `--optimize`). To compile the C yourself:

```sh
fmn make src/Main.fmn --output=main.c
gcc -std=c99 -O2 -fno-strict-aliasing -ffp-contract=off main.c -o main -lm
./main
```

The compiler writes one C99 file (C99 is a version of the C language). It contains the whole **runtime**, the support code
that every program needs.

- **Use `-ffp-contract=off`.** Without it a C compiler may fuse `a * b + c` into one instruction (FMA) on some processors, and
  a `Float` result then differs from Elm's in the last digit. Float printing equals JavaScript's `toString`.
- **Use `-fno-strict-aliasing`**, as `fmn make --output=NAME` does. The program writes a new value into the memory of an old one of
  another type when it can. gcc keeps the order of such accesses without the flag; clang does not promise it. Without the flag
  gcc does not promise a right program either when a record or constructor has more than 255 references (fields that point to
  other data: strings, lists, records in a box).
- `-std=c99 -O2` is the tested setting. `-O3` and clang were measured and are no consistent gain (within 10 % either way,
  nbody under clang is 1.7 times slower). clang works; with sanitizers (tools that check a running program for mistakes) it
  needs `-fuse-ld=bfd`. `-lm` is needed (it adds the maths library); on a glibc (the Linux C library) older than 2.34 add
  `-lpthread` (the program runs `main` on a thread of its own, with a big stack; the stack holds the calls not yet finished).

## 5.2 What you can set

```sh
fmn make src/Main.fmn --no-rc --output=main.c
```

This writes the C without reference counting (5.3). Compiler flags of `fmn make`: **`--rc`** (reference counting, the
default, so the flag changes nothing) and **`--no-rc`** (no counting, 5.3) with `--output=x.c`. **Reference counting** is how
the program knows when to free memory (5.4). **`--dev`** writes the C of a development build.

Build options of the generated C are switches that you give the C compiler. All are optional; the names are provisional and
may be renamed:

| option | what it does |
|---|---|
| `-DFMN_STATS` | print one line of counters on stderr at exit (allocations, live and peak objects, in-place updates, copies, `vec_copy`; chapter 3); with counting, a nonzero exit status if objects are still live |
| `-DFMN_CHECK` | runtime checks: index of a vector read, count overflow |
| `-DFMN_NO_POOL` | plain `malloc`/`free` instead of the size-class pool; use it with valgrind and AddressSanitizer |
| `-DFMN_STACK_MB=n` | stack of the program thread in MB (default 1024; reserved address space, pages are used on demand) |
| `-DFMN_NO_BIG_STACK` | run `main` on the ordinary process stack; also what happens if the thread cannot be created, for example under a small `ulimit -v` |
| `-DFMN_JSON_MAX_DEPTH=n` | nesting limit of `elm/json` (default 1,000,000; 2000 without the big stack) |

(An **allocation** asks for a new piece of memory; `malloc` and `free` are C's functions for it, and the **pool** is the
runtime's own faster way. valgrind and AddressSanitizer are tools that find memory mistakes.)

Environment of the running program (a setting you give it when you start it): `FMN_WARN_COPY=1` (the first copy of a shared
vector prints a line, chapter 3).

Sanitizer build:

```sh
gcc -std=c99 -O1 -g -fsanitize=address,undefined -fno-sanitize-recover=undefined -DFMN_NO_POOL -DFMN_STATS main.c -o main -lm
```

A leak (memory never freed), a use after free or an undefined operation stops the program with a report.

## 5.3 `--no-rc` as an oracle

```sh
fmn make src/Main.fmn --no-rc --output=oracle.c
gcc -std=c99 -O2 -fno-strict-aliasing -ffp-contract=off oracle.c -o oracle -lm
(ulimit -v 4000000; ./oracle)
```

`--no-rc` compiles the same program without reference counts: nothing is ever freed and every vector update copies. The
output must be byte-identical to that of the normal build, so it is a test of the counting. Such a reference to compare
with is called an **oracle**. A counted program that prints something else, crashes or leaves objects alive shows a compiler
bug, not a program bug (please report it). Use it on **small** programs only: a `push` loop is quadratic (ten times as many
elements take about a hundred times as long) and the memory grows without bound. Always cap the memory, as `ulimit -v` does
above.

## 5.4 Memory

- **Reference counting.** Every value on the **heap** (memory that the program asks for while it runs) has an 8-byte header
  `{count, tag, pointer count, size class}`. The count is the number of places that hold the value. A value is freed when
  its last holder goes away, at once, not at a later collection. A program ends with 0 live objects (`FMN_STATS` checks it).
  There is no cycle collector and no tracing (searching the memory for what is still used); cycles (values that point back
  to themselves) cannot be built (as in Elm). A program that runs on one thread counts in the plain way. In a native program
  that runs processes on several threads (chapter 8), values that more than one thread can reach are counted with atomic
  operations, which are safe between threads and slower.
- **What is heap and what is not.** Records and tuples are C structs with value semantics: they are copied like numbers, so
  there is no allocation for a record that stays in a function. Inside a list cell, a custom type or a closure (a function
  together with the values it uses) they are stored inline, that is, in that object's own memory. Custom types, lists,
  strings, closures and vectors are heap objects. `Bool` and `Order` and constructors without fields are plain numbers or
  shared constants.
- **The pool.** Objects come from lists of free blocks, one list per size, so allocating and freeing is a few instructions.
  The hand-written C of the benchmarks with glibc `malloc` instead is 3 times slower on the allocation-heavy `bintree`
  (518 ms against 157 ms).
- **Arrays.** `Vector Int` is 8 bytes per element (`Vector Char` 4, `Bool` 1) plus a 40-byte header; a million `Int`s are
  8 MB. The Elm `Array` costs more per element (boxed words in a tree: each element takes a general 8-byte slot, in small
  blocks linked together). A byte buffer as `Vector Int` costs 8 bytes per byte (the P1 JSON benchmark peaks at 640 MB for
  that reason; a `Vector Word8` stores one byte per element).
- **Peak against hand C.** The peak is the most memory in use at one time. On the Hamming benchmark (10^8) the Firmiana
  program uses 31 MB, hand-written C 26 MB, Rust 26 MB (5.5). Run with `-DFMN_STATS` to see the peak number of live objects
  of your own program.
- **Stack.** 1 GB is reserved (set aside as addresses, not used) so that a non-tail recursion works, such as a hand-written
  fold over a long list. (A recursion is **non-tail** when a function still has work to do after calling itself.) If the
  thread cannot be created (for example under a `ulimit -v` below the stack size) the program silently runs on the ordinary
  process stack, typically 8 MB: build with `-DFMN_STACK_MB=64` for such a limit.

## 5.5 What is fast and what is not

Rule of thumb from the measurements:

- Firmiana C is close to hand-written C for programs that build and take apart **persistent values** (values that are never
  changed, only replaced by new ones: lists, trees, `Dict`, closures, heaps).
- It is close to hand-written C and safe Rust (Rust without `unsafe` code) for loops over a `Vector`.
- It is slower where the Elm code uses `Array`, and where Rust or C can change a record in place.

A **benchmark** is a program written to measure speed. **Hand C** is C written by a person for the same job.

**Vector programs, measured for this guide** (ms per run of the whole process; the work is done once by every version;
answers of all versions agree):

| program | `Array` version | `Vector` version | best hand C | safe Rust O3 | Array / Vector | Vector / hand C | Vector / Rust |
|---|---|---|---|---|---|---|---|
| nbody | 268.2 | **165.9** | 157.6 | 47.1 | 1.6 | 1.05 | 3.5 |
| fannkuch (10) | 736.9 | **214.9** | 153.8 | 118.5 | 3.4 | 1.40 | 1.8 |
| spectral | 38.5 | **13.8** | 12.5 | 13.9 | 2.8 | 1.10 | 0.99 |
| sieve (1 MB) | 322.6 | **29.0** | 24.8 plain, 9.0 unrolled | 13.9 | 11.1 | 1.17 (3.2 against unrolled) | 2.1 |
| hamvec (1000 reps) | 171.7 | **29.3** | 29.4 | 27.3 | 5.9 | 1.00 | 1.07 |

(Firmiana: `--rc`, gcc -O2 -fno-strict-aliasing -ffp-contract=off. Hand C: best of gcc and clang at -O2 and -O3. "Unrolled" is a loop written out
several steps at a time. The sieve has one byte per flag in C and Rust and 8 bytes in a `Vector Int`.)

The `Vector` programs are 1.6 to 11 times faster than the `Array` programs and within 1.0 to 1.4 of hand-written C, except for
the sieve against its unrolled version. Against safe Rust the gap is 1.0 to 2.1, and 3.5 on nbody (records in a `Vector` are
updated with boxed closure calls, that is, through a function value with the record handed over as a separate object, where
Rust mutates a `Copy` struct, that is, changes a small record where it lies). Older `Array` measurements (14 Nov) put the
`Array` versions 2.9 to 26 times behind Rust. If speed matters in a C build, use `Vector`.

**Hamming numbers, the n-th (10^8)** (a three-pointer merge over a growing and trimmed `Vector`):

| 10^8 | Firmiana `Vector` (gcc -O2) | best hand C (gcc -O2) | safe Rust O3 |
|---|---|---|---|
| time, ms | 629.5 | 511.7 | 631.7 |
| max resident memory, MB | 31.1 | 25.8 | 26.4 |
| Firmiana / this | 1.00 | 1.23 | 1.00 |

**Persistent-structure programs** (14 Nov, Firmiana gcc -O2; time of Firmiana divided by the best hand-written C, and by safe
Rust O3):

| program | style | Firmiana / best hand C | Firmiana / Rust |
|---|---|---|---|
| bintree | allocation of trees | 1.20 | 0.27 (Rust `Box` with glibc `malloc` is 3.7 times slower; with an arena Rust is 0.8) |
| mandel | records, `Float` loops | 1.10 | 1.24 |
| wordfreq | `Dict` of words | 1.32 | 2.8 (Rust `BTreeMap` on borrowed slices; 2.4 with owned strings) |
| hamheap | persistent heap | 1.33 | 0.75 |
| sievepq | heap and a stream of closures | 1.28 | 0.64 |
| sievestream | closures | 1.42 | 0.44 |

How to read it: within 1.1 to 1.4 of the best hand C everywhere except the flat-array loops, where `Array` is far behind and
`Vector` closes most of the gap. Rust beats the persistent programs only by changing the algorithm (an **arena**, one big
block for all nodes, instead of allocating each node; a `BinaryHeap` changed in place).

**What is slow, and what to do:**

1. **`Array` in a hot loop** (the loop where the program spends its time). Use `Vector` (`.fmn` files).
2. **A shared `Vector` updated in a loop.** Every update copies the whole vector: look at `vec_copy` in `FMN_STATS` (chapter 3).
3. **`Vector` of records with `String` or `List` fields** needs reference counts on every copy of an element; the remaining gap
   on nbody is mostly allocation of boxed records and closure calls of `foldl` (3.5 times Rust).
4. **Byte buffers as `Vector Int`**: 8 times the memory of a byte array; use `Vector Word8`.
5. **Indexing into long non-ASCII strings** (text with characters other than plain English ones). ASCII text is O(1), the
   same short time at any position; other text uses a scan or an offset cache (positions worked out earlier; FIX2), so
   repeated random access into a very long non-ASCII string is slower than into ASCII.
6. **A regex with catastrophic backtracking** (a pattern that tries the same text in ever more ways) ends the program at the
   step budget (chapter 4), with a message and exit code 1, instead of running for hours.
7. **A `Vector` or `String` that grows inside a `Dict` through `Dict.update`.** This is slow, because every step copies the
   whole of it. For a vector:

<!-- guide: v-dict-update/Main.fmn -->
```elm
add : Int -> Int -> Dict Int (Vector Int) -> Dict Int (Vector Int)
add k i d =
    Dict.update k (Maybe.map (Vector.push i)) d
```

For 1000 pushes, with `FMN_STATS`, this shows `vec_copy 1000`. This form is fast:

<!-- guide: v-dict-insert/Main.fmn -->
```elm
add : Int -> Int -> Dict Int (Vector Int) -> Dict Int (Vector Int)
add k i d =
    case Dict.get k d of
        Just v ->
            let
                d1 =
                    Dict.insert k Vector.empty d
            in
            Dict.insert k (Vector.push i v) d1

        Nothing ->
            d
```

Here `v` is taken out, then an empty vector is put in its place, so that `v` has only one holder and `push` works in place:
`vec_copy 0`. The same form works for a `String`, with `""` in place of `Vector.empty` and `++` in place of
`Vector.push`.

8. **A `String` that grows by `++`.** These forms are fast, because the text grows where it is:

<!-- guide: s-grow/Main.fmn -->
```elm
-- in a loop
dots : Int -> String -> String
dots n text =
    if n == 0 then
        text

    else
        dots (n - 1) (text ++ ".")


-- in a fold
stars : Int -> String
stars n =
    List.foldl (\_ text -> text ++ "*") "" (List.range 1 n)


-- in a tuple
numbered : Int -> ( String, Int )
numbered n =
    List.foldl (\_ ( text, count ) -> ( text ++ "+", count + 1 )) ( "", 0 ) (List.range 1 n)


-- in a record
logged : Int -> { text : String, count : Int }
logged n =
    List.foldl
        (\_ entry -> { entry | text = entry.text ++ "-", count = entry.count + 1 })
        { text = "", count = 0 }
        (List.range 1 n)
```

These three are slow, because each step copies the whole text:

<!-- guide: s-grow-slow/Main.fmn -->
```elm
-- slow: the text is read after the append, in the same expression
readAfter : Int -> String -> Int -> Int
readAfter n text seen =
    if n == 0 then
        seen

    else
        readAfter (n - 1) (text ++ ".") (seen + String.length text)


-- slow: Tuple.first
viaFirst : Int -> ( String, Int )
viaFirst n =
    List.foldl (\_ pair -> ( Tuple.first pair ++ "+", Tuple.second pair + 1 )) ( "", 0 ) (List.range 1 n)


-- slow: a tuple inside a tuple
nested : Int -> ( ( String, Int ), Int )
nested n =
    List.foldl (\_ ( ( text, a ), b ) -> ( ( text ++ "*", a + 1 ), b )) ( ( "", 0 ), 0 ) (List.range 1 n)
```

To make them fast:

- read the text **before** the append: `let size = String.length text in`, then use `size`;
- take the tuple apart in the argument, `\_ ( text, count ) ->`, instead of using `Tuple.first`;
- use one tuple of three, `( text, a, b )`, or a record, instead of a tuple inside a tuple.

## 5.6 Lazy

<!-- guide: l-lazy/Main.fmn -->
```elm
slow : Lazy Int
slow =
    Lazy.makeLazy (\_ -> Debug.log "computing" (6 * 7))


report : () -> ()
report _ =
    Debug.log "twice" (Lazy.lazyValue slow + Lazy.lazyValue slow) |> always ()
```

<!-- guide-out: l-lazy -->
```text
computing: 42
twice: 84
```

The value is asked for twice and computed once: `computing` is printed only one time. It is computed the first time
something asks for it, not when `slow` is made.

`import Lazy` (`.fmn` modules) gives `Lazy a`, a value computed at most once: `makeLazy : (() -> a) -> Lazy a` and
`lazyValue : Lazy a -> a`.

Use `Lazy` for values that are costly to compute (milliseconds) and may go unused or be read more than once: reading 10 of 50
two-millisecond Vectors from a lazy list (a list whose later part is computed only when you ask for it) ran 4.5 times faster
than computing all 50 (C). Avoid it for cheap elements read once: a lazy stream of Ints took 4 times as long as a loop on C,
7 times on WASM and 60 times on JavaScript; there a plain function `() -> a`, a loop or a Vector is better. Do not hold a
stream's **head** (its first cell): a stream defined at top level is kept for the whole run (a million elements: 48 MB
instead of 2 MB on C); build it inside a function. On JavaScript, a stream passed into a loop is kept; create it inside the
loop.

Measured in December 2026 with an earlier build, on an AMD Ryzen 7 7840HS, gcc -O2, WASM under wasmtime 29, JavaScript under node 21.5 (dev build, without
`--optimize`). Each figure is the median of 5 whole-process runs, with process start; memory is peak resident size (the most
memory the process had in use). The JavaScript figures were measured before tail-call loops of programs with `Lazy` were
changed to free the cells they have passed.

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

In a lazy list built as `Cons a (Lazy (LazyList a))` only the tail (the rest of the list) is lazy: the head of a cell is
computed when the cell is made. To skip elements, store `Lazy` elements.

## 5.7 Iter, Stream and LList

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

`0 .. 5 .. 20` is a sequence that counts from 0 to 20 in steps of 5. Such sequences are not `List`s. There are three kinds,
all importable in `.fmn` modules (`import Iter`, `import LList`; `1 .. n` is `Iter.range 1 n` and needs no import):

| | recomputes per traversal | keeps the elements | fuses into a loop | one type for any origin |
|---|---|---|---|---|
| `Iter s a` | yes | no | yes | no (`s` is in the type) |
| `Stream a` (`Iter.toStream`) | yes | no | not expected | yes |
| `LList a` (`LList.fromIter`) | no: computed once | while a cell is held | no | yes |

An `Iter` is a recipe: a first state and a step (a function that gives the next element and the next state). Pipelines of
`map`, `filter`, `take`, ... over it **fuse**: they compile to one loop, and `Iter.toVector` of a counted range allocates once.
Keep pipelines as `Iter`; convert to a `Stream` only where the state type must not show (iterators in a `List` or a record,
the branches of an `if`). `Iter.fromStream` converts back.

**Ranges.** `a .. b` is `Iter.range a b`, both ends included. `a .. step .. b` is `Iter.rangeBy a b step`; the step is the
difference from one element to the next, not the second element (see the output above).

`..` binds looser than `+` and `-` and tighter than `|>`, so neither form needs parentheses there. Write a space before a
negative step (`10 .. -3 .. 1`: `..-` would be read as one operator). Four parts are an error, and so is a range directly in
a list, `[a .. b]`.

At `Int` and the sized integers both forms are counted loops: the number of elements is computed once, the end is never
passed (no wrap at `Word8.maxValue`), and the step is only added. A loop over such a range that reads or sets a vector at the
element, or at the element plus a literal, tests the bounds (is the index inside the vector?) once before it starts, when the
step is a literal and the vector keeps its length (`get`, `set`, `update`, `swap`; not `push`); if an index would be outside,
it runs with a test per access, and so does a loop that calls a function it was given. A `Float` range computes element `i` as
`a + i * step`, so rounding errors do not add up.

An `LList` is a `Lazy` list, `Cons a (Lazy (LList a))`: `LList.fromIter it` runs the steps only as far as the list is read,
each step once, and any number of readers share the cells; `LList.toIter` is its iterator (`take n` forces at most `n` tails).
Use it for an infinite or costly source read piecemeal or more than once; the cost per element is that of `Lazy` (section
5.6), so for cheap elements read once an `Iter` is better. As with `Lazy`, build a long list inside a function and do not
hold its head.

## 5.8 WebAssembly pages: size

```sh
fmn make src/Main.fmn --output=main.html --target=wasm --small
```

This builds a small web page. Open it through a web server, not from disk: `fmn reactor` in the folder, then
`http://localhost:8000/main.html` (chapter 1). A page (`--output=NAME.mjs`, a WebAssembly `NAME.html`, a `.gui` with `--target=wasm`) is
built for both size and speed. Two things make it smaller:

- **`--small`** gives the smallest page: clang `-Oz` (optimise for size), and every allocation is a function call. Use it when
  the download matters more than speed, as for a page that mostly waits for the user. Code that allocates much runs slower:
  about 1.1 times on average over the benchmarks, 1.7 times on the worst of them (binary trees).
- **`wasm-opt`** of [binaryen](https://github.com/WebAssembly/binaryen) (a tool that shrinks WebAssembly) is optional. When
  `FIRMIANA_WASM_OPT` names one, or one is on `PATH`, fmn runs it on the page and prints which; it costs no speed.

Gzipped (compressed for download) `.wasm` of the Firmiana website in December 2026, a large page with a Markdown parser and a syntax
highlighter:

| | without `wasm-opt` | with `wasm-opt` |
|---|--:|--:|
| default | 376 KB | 340 KB |
| `--small` | 290 KB | 267 KB |

The JavaScript file beside the module adds 15 KB. A `--debug` build, a command line program (`NAME.wasm`) and a native
executable are not built this way, and `--small` does not change them.

## 5.9 Tests in the source: EXPECT

A **test** checks that a function gives the result you want. You can write one in a comment, in the same file as the
function:

<!-- guide: p-expect/Main.fmn -->
```elm
module Main exposing (area)

{-# EXPECT area 3 4 == 12 #-}
{-# EXPECT double 5 == 11 #-}


area : Int -> Int -> Int
area width height =
    width * height


double : Int -> Int
double n =
    n * 2
```

In the folder of the project (where `elm.json` is), run:

```sh
fmn test
```

After a line that says it made a development build (made fast, runs slower), it prints:

<!-- guide-out: p-expect -->
```text
FAIL src/Main.fmn:4
    double 5 == 11
    left:  10
    right: 11

expect: 1 passed, 1 failed, 0 crashed
```

- `{-# EXPECT expression #-}` says that the expression must be `True`. Put it on the left margin, not inside a function,
  in a `.fmn` or `.elm` file. You need no test package. (`elm-format` writes it as `{- # EXPECT expression # -}`; that
  works too.)
- The first test passes, so nothing is printed for it. The second is wrong on purpose. A failing comparison shows both
  sides: `left` is what `double 5` gave, `right` is what the test says. (An expression that is not one comparison, such
  as `a == 1 && b == 2`, is shown without sides.)
- `double` is not in the `exposing` list. A test can still use it: private names work.
- `fmn make` ignores these comments, so they change nothing in your program.
- If a test fails or crashes (`Debug.todo`, for example), `fmn test` ends with exit code 2. After a crash the other tests
  still run.

Limits:

- A `{-` or `-}` in the expression without its partner is an error of `fmn test`, also inside a string. For a string,
  the message shows how to write the text in two parts, for example `"{" ++ "-"`.
- A test that never ends hangs the run: there is no time limit. Press Ctrl-C to stop it.
- `EXPECT_CRASH` and `EXPECT_OUTPUT` are not run yet. `fmn test` lists them as not run.
