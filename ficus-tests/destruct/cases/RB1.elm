module Main exposing (main)
import Html exposing (text)

f : Int -> ( Int, Float )
f n =
    let
        { h } =
            case 3 of
                c ->
                    let
                        k y = y - c
                    in
                    { h = k }
    in
    ( h n, h 2.5 )
main = let _ = Debug.log "b1" (f 3) in text "done"
