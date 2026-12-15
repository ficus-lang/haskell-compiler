module Main exposing (main)

import Html exposing (text)


main =
    let
        z =
            Debug.log "rhs" (2 ^ 70)

        _ =
            Debug.log "int" (z + List.length [])

        _ =
            Debug.log "flt" (z + 0.5)
    in
    text "done"
