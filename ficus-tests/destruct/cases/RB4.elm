module Main exposing (main)
import Html exposing (text)

f : Int -> ( Int, Float )
f n =
    let
        ( p, _ ) = ( \x -> x - 3, n )
        q = p
    in
    ( q n, q 2.5 )
main = let _ = Debug.log "b4" (f 3) in text "done"
