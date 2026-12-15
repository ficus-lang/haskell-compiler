module Main exposing (main)

import Html exposing (text)


main =
    let
        n =
            String.length "ab"

        g =
            Debug.log "made" (\x -> let _ = Debug.log "ran" n in x)

        ( h, m ) =
            ( \x -> let _ = Debug.log "ran2" n in x, Debug.log "made2" n )

        _ =
            Debug.log "r" ( g 1, g "s", ( h 2, h "t", m ) )
    in
    text "done"
