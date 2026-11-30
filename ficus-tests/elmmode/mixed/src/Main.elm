module Main exposing (main)

import Lib exposing (Money(..))


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( Debug.log "total" (Lib.total [ 1, 2, 3 ]) |> always (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
