module Main exposing (main)
import Html exposing (text)

f : Int -> ( Int, Float )
f n =
    let
        ( p, _ ) = ( 7, n )
        g x = ( p, x )
        ( a, _ ) = g ()
        ( b, _ ) = g "s"
    in
    ( a + n, b + 0.5 )
main = let _ = Debug.log "a3" (f 3) in text "done"
