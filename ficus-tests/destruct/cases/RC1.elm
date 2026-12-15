module Main exposing (main)
import Html exposing (text)

f : Int -> Float
f n =
    let
        ( p, _ ) = ( \x -> x - 3, n )
        g x = p x
    in
    g 2.5
main = let _ = Debug.log "c1" (f 3) in text "done"
