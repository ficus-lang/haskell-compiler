module Main exposing (main)
import Html exposing (text)

f : Int -> List Float
f n =
    let
        ( xs, _ ) = ( [ 1, 2 ], n )
        g x = x :: xs
    in
    g 0.5
main = let _ = Debug.log "l1" (f 3) in text "done"
