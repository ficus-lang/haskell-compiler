module Main exposing (main)

import Html exposing (text)


f k =
    let
        z =
            let
                a =
                    Debug.log "a" 1

                ( b, _ ) =
                    ( Debug.log "b" 2, k )
            in
            Debug.log "z" (if a + List.length [] > b || a + 0.5 > b then
                a

             else
                b
            )

        g x =
            ( z + x, z + 0.5 )
    in
    ( g k, g (k + 1) )


main =
    let
        _ =
            Debug.log "m" ( f 1, f 2 )
    in
    text "done"
