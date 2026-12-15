module Main exposing (main)
import Html exposing (text)

f : Int -> Float
f n =
    let
        ( area, _ ) = ( \w h -> w * h, n )
        square s = area s s
    in
    square 1.5
main = let _ = Debug.log "c8" (f 3) in text "done"
