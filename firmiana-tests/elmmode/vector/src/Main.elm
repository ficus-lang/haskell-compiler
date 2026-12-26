module Main exposing (main)

import Vector


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( Debug.log "v" (Vector.toList (Vector.fromList [ 1, 2, 3 ])) |> always (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
