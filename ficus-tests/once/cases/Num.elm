module Main exposing (main)

import Html exposing (text)


main =
    let
        k =
            String.length "ab"

        big =
            2 ^ 70

        half =
            2 ^ negate 1

        mid =
            2 ^ 53 + 1

        _ =
            Debug.log "big" ( big + k, big + 0.5 )

        _ =
            Debug.log "half" ( half + k, half + 0.5 )

        _ =
            Debug.log "mid" ( mid + k, mid + 0.5 )
    in
    text "done"
