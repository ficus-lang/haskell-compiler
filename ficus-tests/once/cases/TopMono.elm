module Main exposing (main)

import Html exposing (text)


a =
    Debug.log "a" (String.length "x")


b =
    Debug.log "b" (toFloat a + 0.5)


c =
    Debug.log "c" (a + String.length "x")


d =
    Debug.log "d" (String.length "y")


main =
    let
        _ =
            Debug.log "m" ( c, b, ( toFloat d + 0.5, toFloat a + 0.25, d + String.length "y" ) )
    in
    text "done"
