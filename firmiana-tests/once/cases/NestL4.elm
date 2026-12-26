module Main exposing (main)

import Html exposing (text)


main =
    let
        _ =
            Debug.log "r" ( v4 + List.length [], v4 + 0.5 )

        v4 =
            let
                v3 =
                    let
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
                    if v2 + List.length [] > 100 || v2 + 0.5 > 100 then
                        0

                    else
                        1
            in
            if v3 + List.length [] > 100 || v3 + 0.5 > 100 then
                0

            else
                1
    in
    text "done"
