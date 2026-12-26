module Main exposing (main)
import Html exposing (text)

f : Int -> ( ( Int, Float ), ( Int, Float ) )
f n =
    let
        ( a, b ) =
            let
                ( c, d ) = ( \x -> x - 3, \x -> x * 2 )
            in
            ( c, d )
    in
    ( ( a n, a 2.5 ), ( b n, b 2.5 ) )
main = let _ = Debug.log "d4" (f 3) in text "done"
