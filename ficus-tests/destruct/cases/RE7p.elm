module Main exposing (main)
import Html exposing (text)

-- (the review has `h 0` for `h n - h n`: 2 ^ 70 is 0 as a 64 bit Int, a known difference from Elm)
f : Int -> ( Int, Float )
f n =
    let
        t =
            case 2 ^ 70 of
                c ->
                    let
                        big i = if i <= 0 then c > 5 else big (i - 1)
                    in
                    { h = \y -> if big n then y * 0 + 1 else y * c }
        h = case t of r -> r.h
    in
    ( h n - h n, h 2.5 )
main = let _ = Debug.log "e7" (f 3) in text "done"
