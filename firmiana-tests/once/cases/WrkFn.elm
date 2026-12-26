module Main exposing (main)

import Task


type Msg
    = Tick Int


send k =
    Task.perform Tick (Task.succeed k)


program start =
    let
        none =
            Debug.log "none" []

        step (Tick i) model =
            let
                _ =
                    Debug.log "upd" ( 1 :: none, "s" :: none, model )
            in
            ( model + i + start
            , if i < 3 then
                send (i + 1)

              else
                Cmd.none
            )
    in
    Platform.worker
        { init = \() -> ( start, send 1 )
        , update = step
        , subscriptions = always Sub.none
        }


main : Program () Int Msg
main =
    let
        z =
            Debug.log "rhs" 2
    in
    program (z + List.length [])
