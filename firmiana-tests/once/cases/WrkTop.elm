module Main exposing (main)

import Task


type Msg
    = Tick Int


send k =
    Task.perform Tick (Task.succeed k)


none =
    Debug.log "none" []


update : Msg -> Int -> ( Int, Cmd Msg )
update (Tick i) model =
    let
        _ =
            Debug.log "upd" ( 1 :: none, "s" :: none )
    in
    ( model + i
    , if i < 2 then
        send (i + 1)

      else
        Cmd.none
    )


main : Program () Int Msg
main =
    Platform.worker { init = \() -> ( List.length (1.5 :: none), send 1 ), update = update, subscriptions = \_ -> Sub.none }
