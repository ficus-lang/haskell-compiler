module Lazy exposing (Lazy, makeLazy, lazyValue)

{-| Ficus LAZY-1 (docs/LAZY-DESIGN.md): a memoized lazy value. `makeLazy f` makes a cell that holds `f`; the first `lazyValue` of the
cell calls `f ()` and keeps the result, and every later `lazyValue` of the cell (through any holder of it) returns that result without
calling `f` again. Forcing a cell from inside its own thunk is a crash with a message. Importable from `.fic` modules only; not in the
prelude; a module `Lazy` of the project or of a package wins over this one.

A `Lazy` value behaves as a function for the rest of the language: `==` of two different cells is the crash of `==` on functions,
`Debug.toString` prints `<function>`, and it has no member for `compare`, ports or derived members.

The type is the cell of the run time (runtime/fic_lazy.h; in JavaScript a closure): the compiler recognises it by the constructor
below, which is never built (Ficus.Mono.Lazy), and replaces both functions by the kernels `elm/core:Lazy.<name>`. Their bodies only
give the types.

@docs Lazy, makeLazy, lazyValue

-}


{-| A value computed at most once, when it is first needed.
-}
type Lazy a
    = FicLazyBuiltin


{-| not exposed: tells the compiler that this is the overlay's module and not a module `Lazy` of the project or of a package
-}
ficLazyOverlay : Int
ficLazyOverlay =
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
