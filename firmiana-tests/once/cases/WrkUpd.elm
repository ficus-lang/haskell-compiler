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
            Debug.log "rhs" 2
    in
    Platform.worker
        { init = \() -> ( 0, send 1 )
        , update =
            \(Tick i) model ->
                let
                    k =
                        Debug.log "k" 5

                    ( e, _ ) =
                        Debug.log "e" ( [], i )

                    _ =
                        Debug.log "upd" ( k + i, k + 0.5, ( z, 1 :: e, "s" :: e ) )
                in
                ( model
                , if i < 3 then
                    send (i + 1)

                  else
                    Cmd.none
                )
        , subscriptions = \_ -> Sub.none
        }
