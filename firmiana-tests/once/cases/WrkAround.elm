module Main exposing (main)

import Task


type Msg
    = Tick Int


type Box a
    = Box a Int


send k =
    Task.perform Tick (Task.succeed k)


main : Program () Int Msg
main =
    let
        unused =
            Debug.log "unused" 5

        (Box e k) =
            Debug.log "box" (Box [] 1)

        _ =
            Debug.log "first" ()

        between =
            Debug.log "between" ( 1 :: e, "s" :: e )

        start =
            Debug.log "start" (k + List.length (2.5 :: e))
    in
    case Debug.log "case" ( [], start ) of
        ( none, s ) ->
            let
                _ =
                    Debug.log "inner" (2.5 :: none)

                update (Tick i) model =
                    let
                        _ =
                            Debug.log "upd" ( 1 :: none, "s" :: e, model )
                    in
                    ( model + i + s
                    , if i < 2 then
                        send (i + 1)

                      else
                        Cmd.none
                    )
            in
            Platform.worker { init = \() -> ( s, send 1 ), update = update, subscriptions = \_ -> Sub.none }
