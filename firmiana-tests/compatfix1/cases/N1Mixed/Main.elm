module Main exposing (main)

import Html exposing (text)


main =
    let
        ( r, s ) =
            ( ( 1, 2 ), "s" )

        { k, twice } =
            { k = 7, twice = \x -> x + x }

        ( lt, app ) =
            ( (<), (++) )

        _ =
            Debug.log "r" ( Tuple.first r // 1, Tuple.second r / 4, s )

        _ =
            Debug.log "k" ( k // 2, k / 2 )

        _ =
            Debug.log "twice" ( twice 3, twice 1.25, List.map (\i -> twice (toFloat i / 2)) [ 1, 3 ] )

        _ =
            Debug.log "lt" ( lt 1 2, lt "b" "a", lt 2.5 1.5 )

        _ =
            Debug.log "app" ( app "ab" "cd", app [ 1 ] [ 2, 3 ] )
    in
    text "done"
