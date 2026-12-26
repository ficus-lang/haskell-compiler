module Main exposing (main)

import Helper
import Html exposing (text)


main =
    let
        _ =
            Debug.log "uses" (List.length [ Helper.main, Helper.main ])
    in
    text "done"
