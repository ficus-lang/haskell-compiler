module Main exposing (main)
import Html exposing (text)

f : Int -> Float
f n =
    let
        ( big, _ ) = ( 2 ^ 70, n )
        g x = x + big
    in
    g 0.5
main = let _ = Debug.log "l4" (f 3) in text "done"
