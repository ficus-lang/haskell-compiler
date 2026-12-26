module Main exposing (main)

import Core as List


type alias Pairs id value =
    List.List ( id, value )


out : Pairs Int String
out =
    [ ( 1, "a" ), ( 2, "b" ) ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( Debug.log "out" out |> always (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
