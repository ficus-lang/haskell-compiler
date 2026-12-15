module Main exposing (main)

import Task


type Msg
    = Tick Int


send k =
    Task.perform Tick (Task.succeed k)


top =
    Debug.log "top" 7


main : Program () Int Msg
main =
    let
        z =
            Debug.log "rhs" 2

        mono =
            Debug.log "mono" (String.length "abc")

        ( p, q ) =
            Debug.log "pat" ( [], top )

        go n =
            Debug.log "go" (n + q + z)

        base =
            Debug.log "base" (go 1)
    in
    Platform.worker
        { init = \() -> ( 0, send 1 )
        , update =
            \(Tick i) model ->
                let
                    _ =
                        Debug.log "upd" ( z + i, z + 0.5, ( 1 :: p, "s" :: p, go i + mono + base ) )
                in
                ( model
                , if i < 3 then
                    send (i + 1)

                  else
                    Cmd.none
                )
        , subscriptions = \_ -> Sub.none
        }
