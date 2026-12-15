module Main exposing (main)
import Html exposing (text)

f : Int -> ( Int, Float )
f n =
    let
        ( a, _ ) =
            let
                c = \x -> x - 3
                e y = c y
            in
            ( e, n )
    in
    ( a n, a 2.5 )
main = let _ = Debug.log "d5" (f 3) in text "done"
