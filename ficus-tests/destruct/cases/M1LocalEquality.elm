module Main exposing (main)

import Html exposing (text)

m1 : Int -> ( Bool, Bool, Bool )
m1 n =
    let
        ( same, _ ) =
            ( \a b ->
                let
                    q c =
                        a == c
                in
                q b
            , n
            )
    in
    ( same "ab" ("a" ++ "b"), same [ n ] [ 3 ], same ( 1.5, "x" ) ( 1.5, "x" ) )

main =
    let
        _ =
            Debug.log "r0" (m1 3)

    in
    text "done"
