module Number exposing (main)


main =
    Platform.worker
        { init = \() -> ( Debug.log "init" 40, Cmd.none )
        , update = \msg total -> ( total + msg * 2, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
