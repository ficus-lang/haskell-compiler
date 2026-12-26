module Lazy exposing (Lazy, makeLazy, lazyValue)

{-| Firmiana LAZY-1 (docs/LAZY-DESIGN.md): a memoized lazy value. `makeLazy f` makes a cell that holds `f`; the first `lazyValue` of the
cell calls `f ()` and keeps the result, and every later `lazyValue` of the cell (through any holder of it) returns that result without
calling `f` again. Forcing a cell from inside its own thunk is a crash with a message. Importable from `.fmn` modules only; not in the
prelude; a module `Lazy` of the project or of a package wins over this one.

A `Lazy` value behaves as a function for the rest of the language: `==` of two different cells is the crash of `==` on functions,
`Debug.toString` prints `<function>`, and it has no member for `compare`, ports or derived members.

The type is the cell of the run time (runtime/fmn_lazy.h; in JavaScript a closure): the compiler recognises it by the constructor
below, which is never built (Firmiana.Mono.Lazy), and replaces both functions by the kernels `elm/core:Lazy.<name>`. Their bodies only
give the types.

**When to use it.** Use `Lazy` for values that are costly to compute (milliseconds) and may go unused or be read more than once:
reading 10 of 50 two-millisecond Vectors from a lazy list ran 4.5 times faster than computing all 50 (C). Avoid it for cheap elements
read once: a lazy stream of Ints took 4 times as long as a loop on C, 7 times on WASM and 60 times on JavaScript; there a plain function
`() -> a`, a loop or a Vector is better. Do not hold a stream's head: a stream defined at top level is kept for the whole run (a million
elements: 48 MB instead of 2 MB on C); build it inside a function. On JavaScript, a stream passed into a loop is kept; create it inside the loop.
The figures are in the guide, section 5.6.

@docs Lazy, makeLazy, lazyValue

-}


{-| A value computed at most once, when it is first needed.
-}
type Lazy a
    = FmnLazyBuiltin


{-| not exposed: tells the compiler that this is the overlay's module and not a module `Lazy` of the project or of a package
-}
fmnLazyOverlay : Int
fmnLazyOverlay =
    0


{-| A cell that computes its value with the function the first time `lazyValue` needs it.
-}
makeLazy : (() -> a) -> Lazy a
makeLazy thunk =
    makeLazy thunk


{-| The value of the cell: computed now if this is the first time, the kept value otherwise.
-}
lazyValue : Lazy a -> a
lazyValue cell =
    lazyValue cell
