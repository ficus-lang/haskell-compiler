module Main exposing (main)
import Html exposing (text)

f : Int -> ( Int, Float )
f n =
    let
        { h } =
            { h = \x -> let k y = y - x in k 10 }
    in
    ( h n, h 2.5 )
main = let _ = Debug.log "a2" (f 3) in text "done"
