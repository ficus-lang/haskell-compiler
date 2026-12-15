module Main exposing (main)

import Html exposing (text)


main =
    let
        z =
            let
                _ =
                    Debug.log "before" "x"
            in
            if String.length "ab" == 2 then
                Debug.todo "stop"

            else
                1

        _ =
            Debug.log "never" ( z + List.length [], z + 0.5 )
    in
    text "done"
