module Equal exposing (main)


main =
    Platform.worker
        { init = \() -> ( Debug.log "init" 'x', Cmd.none )
        , update = \msg m -> ( if msg == msg then m else 'y', Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
