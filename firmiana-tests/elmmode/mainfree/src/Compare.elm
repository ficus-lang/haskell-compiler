module Compare exposing (main)


main =
    Platform.worker
        { init = \() -> ( Debug.log "init" 7, Cmd.none )
        , update = \msg m -> ( if msg < msg then m + 1 else m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
