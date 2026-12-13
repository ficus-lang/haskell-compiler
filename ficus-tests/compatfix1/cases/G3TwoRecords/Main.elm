module Main exposing (main)

import Html exposing (text)


main =
    let
        ( getter, setter ) =
            ( .name, \x m -> { m | name = x } )

        _ =
            Debug.log "int" ( getter { name = 4, z = 1.5 }, setter 9 { name = 4, z = 1.5 } )

        _ =
            Debug.log "string" ( getter { name = "n" }, (setter "m" { name = "n" }).name )
    in
    text "done"
