module Main exposing (main)

import Html exposing (text)


main =
    let
        ( xs, k ) =
            Debug.log "rhs" ( [], 3 )

        _ =
            Debug.log "use1" ( 1 :: xs, k + List.length [] )

        _ =
            Debug.log "use2" ( "a" :: xs, k + 0.5 )
    in
    text "done"
