module Main exposing (main)

import Html exposing (text)


testValue : ( Int, Float )
testValue =
    let
        ( f, k ) =
            ( \{ m } -> m + 1, 2 )
    in
    ( f { m = k // 1 }, f { m = 2.5 } )


main =
    let
        _ =
            Debug.log "testValue" testValue
    in
    text "done"
