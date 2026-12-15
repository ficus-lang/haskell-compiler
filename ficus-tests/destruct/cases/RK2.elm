module Main exposing (main)
import Html exposing (text)

-- the right hand side runs once per type, with Debug.log silent after the first (ONCE-1)

-- order and count of effects in the copied right hand side
f : Int -> ( Int, Float )
f n =
    let
        ( h, _ ) = let _ = Debug.log "rhs" n in ( \x -> x - 3, n )
    in
    ( h n, h 2.5 )
-- nested destructuring lets inside copied right hand sides, used in both shapes
g : Int -> ( List Int, List Float )
g n =
    let
        ( a, b ) =
            let
                ( c, d ) = ( [ 1, 2 ], \x -> x :: [] )
                ( e, _ ) = ( c ++ d 3, c )
            in
            ( e, d )
    in
    ( n :: a, List.map (\x -> x / 2) a ++ b 1.5 )
main = let
        _ = Debug.log "k2" (f 3)
        _ = Debug.log "k3" (g 3)
       in text "done"
