module Main exposing (main)

import Html exposing (text)


big =
    Debug.log "big" (2 ^ 70)


main =
    let
        _ =
            Debug.log "float" (big / 2)

        _ =
            Debug.log "int" (modBy 1 (big + List.length []))
    in
    text "done"
