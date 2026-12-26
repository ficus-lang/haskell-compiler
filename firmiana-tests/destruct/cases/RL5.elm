module Main exposing (main)
import Html exposing (text)

f : List Int -> ( Float, Float )
f xs =
    let
        { mean, scale } =
            { mean = \ys -> List.sum ys / 2, scale = \k y -> k * y }
        twice v = scale 2 v
    in
    ( mean [ 1.5, 2 ], twice 2.5 + toFloat (twice (List.sum xs)) )
main = let _ = Debug.log "l5" (f [ 3, 4 ]) in text "done"
