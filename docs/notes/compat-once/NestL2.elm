module Main exposing (main)

import Html exposing (text)


main =
    let
        _ =
            Debug.log "r" ( v2 + List.length [], v2 + 0.5 )

        v2 =
            let
                v1 =
                    let
                        v0 =
                            Debug.log "leaf" 1
                    in
                    if v0 + List.length [] > 100 || v0 + 0.5 > 100 then
                        0

                    else
                        1
            in
            if v1 + List.length [] > 100 || v1 + 0.5 > 100 then
                0

            else
                1
    in
    text "done"
