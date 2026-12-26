module Main exposing (main)
import Html exposing (text)

type alias R a = { p : a, q : a }
f : Int -> ( R Int, R Float, String )
f n =
    let
        ( ({ p, q } as r), s ) = ( { p = 1, q = 2 }, "x" )
    in
    ( { r | p = n }, { r | q = 2.5 }, s ++ Debug.toString ( p + n, q + 0.5 ) )
main = let _ = Debug.log "a8" (f 3) in text "done"
