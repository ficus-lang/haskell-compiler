module Step exposing (Step(..), Next(..), loop)

{-| Firmiana ITER-a (docs/ITER-DESIGN.md section 2): the two step types of loops and iterators, and the general tail loop.
Importable from `.fmn` modules only; not in the prelude; a module `Step` of the project or of a package wins over this one.

@docs Step, Next, loop

-}


{-| The result of one turn of `loop`: go on with a new state, or end with the answer (the names of elm/parser's `Step`;
it is a type of its own).
-}
type Step state a
    = Loop state
    | Done a


{-| The result of one step of an iterator: an element and the state behind it, no element this time (a new state), or the end.
-}
type Next a s
    = Yield a s
    | Skip s
    | Stop


{-| Run the function on the state until it answers `Done`. It is a loop: any number of turns, no stack growth.

    loop ( 10, 1 ) (\( n, p ) -> if n <= 0 then Done p else Loop ( n - 1, p * 2 ))
    --> 1024

-}
loop : state -> (state -> Step state a) -> a
loop state f =
    case f state of
        Loop next ->
            loop next f

        Done answer ->
            answer
