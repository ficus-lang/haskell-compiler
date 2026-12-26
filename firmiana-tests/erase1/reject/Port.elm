port module Main exposing (main)

-- A port refuses a custom type, erased or not, with Elm's report.


type Meters
    = Meters Float


port out : Meters -> Cmd msg


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( (), out (Meters 1) )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
