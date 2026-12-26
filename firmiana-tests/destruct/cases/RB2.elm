module Main exposing (main)
import Html exposing (text)

f : Int -> ( Int, String )
f n =
    let
        ( g, _ ) = ( .a, n )
        ( h, _ ) = ( g, n )
    in
    ( h { a = n, b = 1.5 }, h { a = "s", c = [ 1 ] } )
main = let _ = Debug.log "b2" (f 3) in text "done"
