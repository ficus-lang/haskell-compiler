module Main exposing (main)


type alias A appendable =
    { a : appendable }


type Box
    = Box (A Float)


out : Float
out =
    case Box { a = 1.5 } of
        Box r ->
            r.a


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( Debug.log "out" out |> always (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
