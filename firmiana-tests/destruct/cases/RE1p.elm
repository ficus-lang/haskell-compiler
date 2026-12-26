module Main exposing (main)
import Html exposing (text)

f : Int -> ( Int, Float )
f n =
    let
        t =
            case { p = 3, q = [] } of
                c ->
                    let
                        big i =
                            if i <= 0 then c.p > 2 else big (i - 1)
                    in
                    { h = \y -> if big n then y + c.p else y - c.p }
        h = case t of r -> r.h
    in
    ( h n, h 2.5 )
main = let _ = Debug.log "e1" (f 3) in text "done"
