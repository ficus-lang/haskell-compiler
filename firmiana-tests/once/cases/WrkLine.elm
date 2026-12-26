module Main exposing (main)

import Task


type Msg
    = Tick Int


send k =
    Task.perform Tick (Task.succeed k)


main : Program () Int Msg
main =
    let
        _ =
            Debug.log "only" ()
    in
    Platform.worker
        { init = \() -> ( 1, send 1 )
        , update = \(Tick i) model -> always ( model + i, Cmd.none ) (String.length "upd")
        , subscriptions = \_ -> Sub.none
        }
