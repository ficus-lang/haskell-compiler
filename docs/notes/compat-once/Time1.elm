module Main exposing (main)

import Html exposing (text)


loop : Int -> number -> number -> number
loop n a b =
    if n <= 0 then
        a

    else
        loop (n - 1) b (b - a)


heavy : Int -> ( Int, Float )
heavy n =
    let
        z =
            loop n 1 3
    in
    ( z + List.length [], toFloat (z + 1) )


main =
    let
        _ =
            Debug.log "r" (heavy (String.length "abc" * 100000000))
    in
    text "done"
