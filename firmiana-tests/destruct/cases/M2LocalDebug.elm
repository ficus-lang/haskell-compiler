module Main exposing (main)

import Html exposing (text)

m2 : Int -> ( String, String, String )
m2 n =
    let
        ( shown, _ ) =
            ( \a ->
                let
                    q u =
                        Debug.toString ( a, u )
                in
                q ()
            , n
            )
    in
    ( shown "ab", shown [ n ], shown ( 1.5, 'x' ) )

main =
    let
        _ =
            Debug.log "r0" (m2 3)

    in
    text "done"
