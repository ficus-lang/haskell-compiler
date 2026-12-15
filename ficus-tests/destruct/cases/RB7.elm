module Main exposing (main)
import Html exposing (text)

f : Int -> Float
f n =
    let
        ( p, _ ) = ( 7, n )
        g x = let ( q, _ ) = ( p, x ) in q
    in
    g "a" / 2
main = let _ = Debug.log "b7" (f 3) in text "done"
