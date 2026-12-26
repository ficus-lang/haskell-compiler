module Main exposing (main)
import Html exposing (text)

f : Int -> Int
f n =
    let
        ( g, _ ) = ( .a, n )
        ( h, _ ) = ( g, n )
        ( i, _ ) = ( h, n )
    in
    i { a = n, b = 1.5 }
main = let _ = Debug.log "b3" (f 3) in text "done"
