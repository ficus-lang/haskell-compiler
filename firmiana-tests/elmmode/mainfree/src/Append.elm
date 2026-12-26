module Append exposing (main)


main =
    Platform.worker
        { init = \() -> ( Debug.log "init" "a", Cmd.none )
        , update = \msg m -> ( if msg ++ msg == msg then m ++ m else m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
