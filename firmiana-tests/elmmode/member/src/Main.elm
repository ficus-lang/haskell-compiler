module Main exposing (main)


type Money
    = Money Int
    where
        zero : Money
        zero = Money 0


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
