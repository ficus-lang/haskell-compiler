module Main exposing (main)

import Task


type Msg
    = Tick Int


send k =
    Task.perform Tick (Task.succeed k)


main : Program () Int Msg
main =
    let
        z =
            Debug.log "rhs" (String.length "ab")
    in
    Platform.worker
        { init = \() -> ( 0, send 1 )
        , update =
            \(Tick i) model ->
                let
                    _ =
                        Debug.log "upd" ( z + i )
                in
                ( model
                , if i < 3 then
                    send (i + 1)

                  else
                    Cmd.none
                )
        , subscriptions = \_ -> Sub.none
        }
