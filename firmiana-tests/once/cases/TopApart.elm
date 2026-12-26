module Main exposing (main)

import Html exposing (text)


big =
    Debug.log "big" (2 ^ 70)


a =
    Debug.log "a" (modBy 1 (big + List.length []))


b x =
    Debug.log "b" (big / x)


main =
    let
        _ =
            Debug.log "main" ( a, b 2 )
    in
    text "done"
