module Main exposing (main)

import Html exposing (text)


testValue : ( Int, Float )
testValue =
    let
        ( { p }, q ) =
            ( { p = 9 }, 4 )
    in
    ( p // q, p / q )


main =
    let
        _ =
            Debug.log "testValue" testValue
    in
    text "done"
