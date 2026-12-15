module Main exposing (main)
import Html exposing (text)

f : Int -> ( Int, Float )
f n =
    let
        { w } =
            let
                ( a, b ) = ( 3, 4 )
                z = a * b
            in
            { w = ( z, a ) }
        ( x, y ) = w
    in
    ( x + n, y + 0.5 )
main = let _ = Debug.log "b8" (f 3) in text "done"
