module DebugUse exposing (main)


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> Debug.log "x" ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
