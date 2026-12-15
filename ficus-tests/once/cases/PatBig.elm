module Main exposing (main)

import Html exposing (text)


main =
    let
        ( big, s ) =
            Debug.log "rhs" ( 2 ^ 70, "s" )

        _ =
            Debug.log "float" ( big / 2, s )

        _ =
            Debug.log "int" (modBy 1 (big + List.length []))
    in
    text "done"
