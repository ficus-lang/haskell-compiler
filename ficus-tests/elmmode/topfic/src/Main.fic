module Main exposing (main)


type alias A appendable =
    { a : appendable }


out : A Int
out =
    { a = 0 }


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( Debug.log "out" out |> always (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
