module Main exposing (main)
import Html exposing (text)

f : Int -> Int
f n =
    let
        ( get, _ ) = ( .a, n )
        g r = get r
    in
    g { a = n, b = "x" }
main = let _ = Debug.log "c4" (f 3) in text "done"
