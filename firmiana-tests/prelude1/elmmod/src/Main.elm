module Main exposing (main)



v : Vector Int
v =
    Vector.empty

main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( Debug.log "out" v |> always (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
