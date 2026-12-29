# 3. Vector: a flat array that updates in place

<!-- guide: v-basic/Main.fmn -->
```elm
squares : Vector Int
squares =
    Vector.initialize 6 (\i -> i * i)
```

This makes a vector that holds the six numbers 0, 1, 4, 9, 16 and 25. `Vector.initialize 6` calls the function with
0, 1, 2, 3, 4 and 5 and keeps the results. It reads like `Array.initialize`.

In a `.fmn` file the name of the type, `Vector`, is known without an import, so you can write it in a type signature. Its
functions, such as `Vector.initialize`, need `import Vector`.

`Vector a` is a new type of the core library (the library that comes with the language). It is a sequence of values
stored side by side in one unbroken block of memory. It has the same functions as `Array`. The difference is what
happens when you change one:

- If only one part of the program holds the vector, it is **updated in place**: the new value is written into the
  memory the vector already has.
- If someone else holds it too, the update copies it first. The other holder still sees the old values.

`Vector` is available in `.fmn` files only (Firmiana's own source files). A plain Elm file (`.elm`) gets Elm's
MODULE NOT FOUND error. It works in all three kinds of output: C (for native programs), WebAssembly and JavaScript.

## 3.1 Vector against Array

The same steps on an `Array` and on a `Vector` give the same results. Each function below adds 3 times `n`, then 3
times `n - 1`, and so on. It calls itself to do the next step, which is how a loop is written in Elm.

<!-- guide: v-array-same/Main.fmn -->
```elm
fillArray : Int -> Array Int -> Array Int
fillArray n acc =
    if n == 0 then
        acc

    else
        fillArray (n - 1) (Array.push (n * 3) acc)


fillVector : Int -> Vector Int -> Vector Int
fillVector n acc =
    if n == 0 then
        acc

    else
        fillVector (n - 1) (Vector.push (n * 3) acc)
```

The program builds both from `n = 5`. It then sets element 1 to 0 (the first element is number 0), asks both for some
elements, and prints both:

<!-- guide-out: v-array-same -->
```text
array: [15,0,9,6,3]
vector: [15,0,9,6,3]
same get: (True,True)
Array prints as: Array.fromList [15,12,9,6,3]
Vector prints as: Vector.fromList [15,12,9,6,3]
```

Only the module name changes, and the name printed.

**What you gain with `Vector`** is speed. Reading or changing an element goes straight to it, and a change writes into the
memory the vector already has. A benchmark is a program written to measure speed. On five of them, the `Vector` version
is 1.7 to 10.5 times faster than the `Array` version (nbody 1.7, spectral 2.7, fannkuch 3.6, hamvec 6.1, sieve 10.5).
It also needs less memory: a `Vector Int` takes 8 bytes per element. See
[5.5](05-running-and-performance.md#55-what-is-fast-and-what-is-not) for the numbers against C and Rust.

**What you give up:** `Vector` is not there in Elm, and changing a vector that is **shared** (held in more than one place) copies all of
it.

So:

- Use `Vector` when you want speed in a C build (a native program) and mostly go on with the newest version of your data.
- Use `Array` when the program must also build as Elm.
- Use `Array` too when you keep many old versions of a long sequence: a change to an `Array` copies only a few small
  pieces of it.

**Optional reading: how the two differ inside.** You can go on with 3.2 without it.

| | `Array` | `Vector` |
|---|---|---|
| Representation | Elm's tree of 32 element nodes (as in Elm) | one flat block: header, length, capacity, elements |
| Element storage | every element is a boxed word | by layout: `Int`, `Float` (8 bytes), `Char` (4), `Bool` (1), records and tuples of those inline; other values as one pointer |
| `get` | walks the tree | one bounds test and a load |
| `set`, `push` on a unique value | in place, through the tree | in place, O(1); `push` grows by doubling |
| `set`, `push` on a shared value | copies | copies the whole vector, O(n) |
| Printed as | `Array.fromList [1,2]` | `Vector.fromList [1,2]` |
| `==` | by length and elements | by length and elements |
| `comparable` | no | no |
| Available in `.elm` files | yes | no |

The words in the table:

- A **tree of 32 element nodes**: the elements sit in small groups of 32, and further small blocks point to the groups.
- A **header** is a few bytes of bookkeeping at the start of a block. The **capacity** is the number of elements the
  block has room for, which may be more than its **length**, the number it holds now.
- A **boxed word** is one slot of 8 bytes that can hold any kind of value. A value that does not fit in it, such as a
  record, is stored somewhere else, and the slot holds its address.
- A **pointer** is such an address. **Inline** means stored in the block itself, with no pointer to follow. The
  **layout** is how the elements are arranged in memory.
- A **bounds test** checks that the index is not out of range. A **load** reads from memory.
- A value is **unique** when only one place holds it, and **shared** when more than one does.
- **O(1)**: the time does not grow with the length of the vector. **O(n)**: the time grows with the length.
- **`comparable`** is Elm's word for values that work with `<` and can be `Dict` keys. A vector is not one.

## 3.2 The API

The API is the set of functions you can call. Here are some of them at work on `squares`, the vector from the top of
this chapter. `Debug.log` prints a label and then a value:

<!-- guide: v-basic/Main.fmn -->
```elm
        _ =
            Debug.log "get 3 / get 9" ( Vector.get 3 squares, Vector.get 9 squares )

        _ =
            Debug.log "set 0 / set 9" ( Vector.toList (Vector.set 0 -1 squares), Vector.toList (Vector.set 9 -1 squares) )
```

The whole program prints:

<!-- guide-out: v-basic -->
```text
squares: Vector.fromList [0,1,4,9,16,25]
length: 6
get 3 / get 9: (Just 9,Nothing)
set 0 / set 9: ([-1,1,4,9,16,25],[0,1,4,9,16,25])
push: [0,1,4,9,16,25,36]
slice 1 3 / slice -2 6: ([1,4],[16,25])
append: [0,1,4,9,16,25,100,101]
map / foldl: ([1,2,5,10,17,26],55)
filter: [0,4,16]
equal: (True,False)
initialize 0 / repeat -3: (0,0)
```

`get` gives a `Maybe`: `Just 9`, or `Nothing` for index 9, which does not exist. An index out of range never crashes.
Note the second line of `set`: `squares` itself is not changed.

All the functions:

```text
empty  singleton  initialize  repeat  withCapacity  fromList  toList
isEmpty  length  get  set  update  swap  push  append  slice
map  indexedMap  foldl  foldr  filter  toIndexedList
sort  sortBy  sortWith
```

Each one means what the `Array` function of the same name means. `Array` has no `swap`, no `withCapacity` and no
sorting. There is no `pop`.

The three sorts work like `List.sort`, `List.sortBy` and `List.sortWith`:

<!-- guide: v-sort/Main.fmn -->
```elm
        v =
            Vector.fromList [ 3, -4, 2 ]

        ascending =
            Vector.sort v

        bySize =
            Vector.sortBy abs v

        descending =
            Vector.sortWith (\a b -> compare b a) v
```

<!-- guide-out: v-sort -->
```text
sorted: (Vector.fromList [-4,2,3],Vector.fromList [2,3,-4],Vector.fromList [3,2,-4])
```

`sort` puts the smallest first. `sortBy f` orders the elements by what `f` gives for each. `sortWith cmp` uses your own
comparison. All three are stable: elements that compare as equal keep their order. `sort` and `sortWith` sort in place
when the vector has one holder, and sort a copy when it is shared.

In detail:

- `get i v`: `Nothing` when out of range. `set i x v` and `swap i j v`: the vector unchanged when an index is out of range.
  `update i f v`: unchanged when out of range, else `set i (f x)`.
- `slice from to v`: the index rule of `Array.slice` (negative counts from the end).
- `initialize n f`, `repeat n x`: the empty vector when `n <= 0`.
- `foldl` goes first to last, `foldr` last to first, `map` and `indexedMap` first to last, and **`filter` calls its
  test function from the last element to the first**, as `Array.filter` does. You can only see this through `Debug.log`.
- `withCapacity n` makes an empty vector with room for `n` elements, so a loop of `push` never has to get a bigger
  block. The name is provisional (it may change).
- `Vector.map` builds a new vector (the element type may change). It does not reuse the old memory.
- Writing `Vector.fromList [ a, b, c ]` with a list written out like this builds the vector directly, without the list.
- Equality `==` on vectors compares length and elements. A vector is not `comparable`.

## 3.3 In place when unique

<!-- guide: v-warn/Main.fmn -->
```elm
-- `v` is still used after the update, so the update has to copy it
bump : Vector Int -> ( List Int, List Int )
bump v =
    ( Vector.toList (Vector.set 0 99 v), Vector.toList v )
```

`bump` sets element 0 to 99. It returns two lists: the changed vector, and `v`. For the vector `[1,2,3]` it prints:

<!-- guide-out: v-warn -->
```text
bump: ([99,2,3],[1,2,3])
```

`v` still holds 1, 2, 3. A vector is an immutable value: it never changes as far as your program can see.
`Vector.set 0 99 v` gives a new vector and leaves `v` as it was.

To do that cheaply, the program keeps a count with each vector: how many places hold it. This is called **reference
counting** (see [5.4 Memory](05-running-and-performance.md#54-memory)).

- If the count is 1, the update writes into the existing block.
- If the vector is still used afterwards, the update copies the whole block first.

You never write anything different. You only have to keep the vector from being shared when you want speed.

In `bump`, `v` is used again after the update (`Vector.toList v`), so the update must copy it. You can ask the program to tell you.
Start it with `FMN_WARN_COPY=1` set, like this: `FMN_WARN_COPY=1 ./main`. It says so, once, and names the function:

<!-- guide-out: v-warn stderr -->
```text
FMN_WARN_COPY: Vector.set copies a shared vector of 3 elements (2 references to it) in Main.bump; later copies are not reported
```

Only **counted builds** (builds that keep the counts, which is the default) can tell. A `--no-rc` build keeps no counts
and never frees memory. It copies on every update, so a loop of `push` is quadratic there: ten times as many elements
take about a hundred times as long. Use `--no-rc` only for small programs, as a
[reference to compare the output with](05-running-and-performance.md#53---no-rc-as-an-oracle).

## 3.4 Counters: FMN_STATS and FMN_WARN_COPY

A program can count what it did with memory. To try it, write the C yourself and switch the counters on when you
compile it:

```sh
fmn make src/Main.fmn --output=main.c
gcc -std=c99 -O2 -fno-strict-aliasing -ffp-contract=off -DFMN_STATS main.c -o main -lm
./main
```

At the end the program prints one line like this, from the program in 3.5:

<!-- guide-out: v-fast stderr -->
```text
FMN_STATS: allocs 6 live 0 peak 2 dup 2 drop 4 free_slow 2 reuse_hit 0 reuse_miss 0 inplace 1991 copied 9 pap_steal 0 clo_steal 0 vec_copy 0
```

- **`FMN_STATS`** is a C macro of the generated program: a switch that you give the C compiler with `-D`, as above. At
  exit the program prints the line on stderr (its error output):
  `FMN_STATS: allocs live peak dup drop free_slow reuse_hit reuse_miss inplace copied pap_steal clo_steal vec_copy`.
  - **`vec_copy`** is the number of vector updates that had to copy because the vector was shared. This is the number to watch.
  - `inplace` counts updates done in place (arrays and vectors).
  - `copied` counts the copies of an array or vector, also when it grows.
  - `live` is the number of objects (blocks of memory) still in use at exit. A counted program with `FMN_STATS` exits with
    a nonzero status (it reports failure) if this is not 0. That is a check for a leak, memory that is never freed.
  - `peak` is the largest number of live objects.
- **`FMN_WARN_COPY=1`** is an environment variable of the running program (a setting you give it when you start it). It
  works in counted builds and needs no macro. The first copy of a shared vector prints the line shown in 3.3. Later
  copies are not reported. Planned: a warning from the compiler for the same thing.

## 3.5 Writing fast code

**Pass the vector on, and do not use the old name again.** These two loops each take a vector and hand a changed one to
the next step. `fill` adds numbers to it. `bump` adds 1 to each element:

<!-- guide: v-fast/Main.fmn -->
```elm
fill : Int -> Int -> Vector Int -> Vector Int
fill i n acc =
    if i >= n then
        acc

    else
        fill (i + 1) n (Vector.push (i * i) acc)


bump : Int -> Int -> Vector Int -> Vector Int
bump i n v =
    if i >= n then
        v

    else
        bump (i + 1) n (Vector.update i (\x -> x + 1) v)
```

The value that a loop builds up and passes on, like `acc` here, is called its **accumulator**. A loop that passes it on
in this way keeps it unique. With 1000 elements, and built with `FMN_STATS` (3.4), the program prints this line:

<!-- guide-out: v-fast stderr -->
```text
FMN_STATS: allocs 6 live 0 peak 2 dup 2 drop 4 free_slow 2 reuse_hit 0 reuse_miss 0 inplace 1991 copied 9 pap_steal 0 clo_steal 0 vec_copy 0
```

There are 2000 updates and 0 copies of a shared vector (`vec_copy 0`). The 9 `copied` are `fill` moving to a block
twice the size when the old one is full; `Vector.withCapacity n` avoids them.

Now suppose you want to be able to undo the changes. So the loop keeps every old vector in a list, here called `undo`:

<!-- guide: v-slow/Main.fmn -->
```elm
bump : Int -> Int -> Vector Int -> List (Vector Int) -> ( Vector Int, List (Vector Int) )
bump i n v undo =
    if i >= n then
        ( v, undo )

    else
        bump (i + 1) n (Vector.update i (\k -> k + 1) v) (v :: undo)
```

The list still holds `v`, so the update must leave `v` alone and write into a copy. It copies at every step:

<!-- guide-out: v-slow stderr -->
```text
FMN_STATS: allocs 2009 live 0 peak 2001 dup 1003 drop 1008 free_slow 6 reuse_hit 0 reuse_miss 0 inplace 991 copied 1009 pap_steal 0 clo_steal 0 vec_copy 1000
```

That is 1000 copies of the whole vector for 1000 updates, and `peak 2001` shows that all the old vectors stay alive. The
copies are the price of the history. If you do not need the old versions, do not keep them. If you do, an `Array` may
be the better choice (3.1).

Rules of thumb:

1. **One owner.** Update the vector you were handed and return it. Do not store it in two places, and do not read the
   old value after the update. A vector held in a record field, a closure (a function together with the values it uses)
   or a second variable counts as another holder. (A simple read of the old vector in the same expression, such as
   `Vector.length v` after the update, is done first by the compiler and causes no copy. Do not count on it.)
2. **No sharing in loops.** A grid can be a vector of rows, each row a vector. This way of building it has a trap:

<!-- guide: v-repeat-shared/Main.fmn -->
```elm
grid : Int -> Vector (Vector Int)
grid n =
    Vector.repeat n (Vector.repeat n 0)
```

`Vector.repeat n x` puts the *same* `x` in every slot. So all the rows are one shared row. The first update of each row
has to copy it. Painting the diagonal of a 100 by 100 grid copies 99 times (the last row is by then the only holder of the
shared one):

<!-- guide-out: v-repeat-shared stderr -->
```text
vec_copy 99
```

Build with `Vector.initialize n (\_ -> ...)` and each row is its own (`vec_copy 0`, 10,300 in-place writes). Then
`Vector.update y (Vector.set x v)` is in place on both levels:

<!-- guide: v-nested/Main.fmn -->
```elm
grid : Int -> Vector (Vector Int)
grid n =
    Vector.initialize n (\_ -> Vector.repeat n 0)


paint : Int -> Int -> Vector (Vector Int) -> Vector (Vector Int)
paint i n g =
    if i >= n then
        g

    else
        paint (i + 1) n (Vector.update i (Vector.set i 1) g)
```

3. **`update` with a lambda or a partial application** is the fastest way to change an element. A lambda is a function
   written on the spot, such as `\x -> x + 1`. A partial application is a function given only some of its arguments,
   such as `Vector.set i 1`. The compiler writes the function out in place of the call, so a record element is changed
   without asking for new memory (no allocation). `Vector.get` followed by `set` also works.
4. **Prefer the library loops** (`foldl`, `initialize`, `map`, `filter`): they build their result with in-place pushes.
5. **Size the vector.** `Vector.withCapacity n` plus `push` avoids moving to a bigger block. `initialize n f` and
   `repeat n x` allocate once.
6. **`slice` of a unique vector cuts in place**, so a queue read from the front is cheap. This drops the first element
   `n` times:

<!-- guide: v-slice/Main.fmn -->
```elm
dropFront : Int -> Vector Int -> Vector Int
dropFront n v =
    if n == 0 then
        v

    else
        dropFront (n - 1) (Vector.slice 1 (Vector.length v) v)
```

Starting with the numbers 0 to 999, 900 steps leave 100 elements, the first of which is 900:

<!-- guide-out: v-slice -->
```text
left: (100,Just 900)
```

Those 900 `slice` steps copy nothing (`vec_copy 0`). In the same way, `append a b` extends `a` in place when it is unique
and has room.

7. **Layout.** `Vector Int` uses 8 bytes per element, `Vector Float` 8, `Vector Char` 4, `Vector Bool` 1. A record of
   scalars (single values such as numbers) is stored inline: its fields sit side by side in the vector's own block, a
   flat struct per element. A record with a `String` or `List` field is stored inline with a pointer map (a note of which
   fields are pointers). A `Vector Int` of a million elements is 8 MB. The sized integers (whole numbers of a fixed size,
   `import Word8 exposing (Word8)` and so on) are stored at their own width, so use `Vector Word8` for a byte buffer.
8. **Out of range is a silent no-op** for `set`, `swap`, `update`: nothing happens and nothing is reported. So a wrong
   index shows as a wrong answer, not a crash. Test with `FMN_CHECK` (a build macro: `-DFMN_CHECK` tests every index read).

Each update has to know that the vector has only one holder. In many loops the compiler checks this once, before the
loop, and not at every step (C and WebAssembly).

## 3.6 The module rule

This program has its own file `src/Vector.fmn`, which makes a 2D vector (a point with two coordinates):

<!-- guide: v-local/Main.fmn -->
```elm
import Vector exposing (Vector)


-- this is the project's own `Vector` (a 2D vector), not the flat array type of the core library
v : Vector
v =
    Vector.make 3 4
```

It prints the length of the line from the origin to (3, 4):

<!-- guide-out: v-local -->
```text
length: 5
```

Here `import Vector` means the project's file. `Vector` is a module of the core overlay (the modules that Firmiana adds
to Elm's core library), not a package. **A module named `Vector` in your project, or in a package you depend on, wins
over it.** Then `import Vector` means yours, and the core one is unreachable under that name. Nothing else changes.

A package that itself imports the core `Vector` builds (the overlay is passed to packages). The same rule holds for `Bitwise64`.

## 3.7 Not there yet

- No literal syntax (a way to write a vector out directly, `[| 1, 2, 3 |]` or similar): planned. Write
  `Vector.fromList [ 1, 2, 3 ]`.
