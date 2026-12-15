module Main exposing (main)
import Html exposing (text)

f : List Int -> ( List Float, Float )
f ns =
    let
        ( total, count ) =
            List.foldl (\_ ( t, c ) -> ( t + 1, c + 1 )) ( 0, 0 ) ns
        mean = total / count
        ( lo, hi ) = ( 1, 10 )
        clampAll = List.map (\x -> clamp lo hi x)
        scale x = (x - lo) / (hi - lo)
    in
    ( clampAll [ 0.5, 5.5, 11.5 ], mean + scale 4.6 )
main = let _ = Debug.log "e4" (f [ 1, 2, 3, 4 ]) in text "done"
