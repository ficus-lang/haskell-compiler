module Main exposing (main)

import Html exposing (text)


testValue : ( Int, Float )
testValue =
    let
        { h } =
            { h = \x -> x - 3 }
    in
    ( h 5, h 2.5 )


main =
    let
        _ =
            Debug.log "testValue" testValue
    in
    text "done"
