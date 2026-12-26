module Main exposing (main)

import Html exposing (text)


make log n =
    let
        z =
            let
                _ =
                    log (n + 1)
            in
            3

        ( y, _ ) =
            ( let
                _ =
                    log (n + 2)
              in
              4
            , n
            )
    in
    ( ( z + n, z + 0.5 ), ( y + n, y + 0.5 ) )


main =
    let
        _ =
            Debug.log "r" ( make (Debug.log "captured") (String.length "ab"), make (\_ -> 0) 1 )
    in
    text "done"
