module Main exposing (main)

import Helper
import Html exposing (text)


main =
    let
        _ =
            Debug.log "which" "root"

        _ =
            Debug.log "greeting" Helper.greeting
    in
    text "done"
