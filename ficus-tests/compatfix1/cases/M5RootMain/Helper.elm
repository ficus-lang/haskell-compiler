module Helper exposing (greeting, main)

import Html exposing (text)


greeting : String
greeting =
    "hello"


main =
    let
        _ =
            Debug.log "which" "helper"
    in
    text "helper"
