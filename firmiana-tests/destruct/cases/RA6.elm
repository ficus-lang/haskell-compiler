module Main exposing (main)
import Html exposing (text)

f : Int -> ( Int, Float )
f n =
    let
        { h } =
            { h = \x -> let ( k, _ ) = ( x - 1, 2 ) in List.map (\y -> y - k) [ 10 ] }
        s = List.sum (h n)
        t = List.sum (h 2.5)
    in
    ( s, t )
main = let _ = Debug.log "a6" (f 3) in text "done"
