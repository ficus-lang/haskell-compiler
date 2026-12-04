module Phantom exposing (main)


main =
    Platform.worker
        { init = \() -> ( Debug.log "init" (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
