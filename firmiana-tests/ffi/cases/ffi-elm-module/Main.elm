module Main exposing (main)

import Platform


extern "fx_add" add : Int -> Int -> Int


boolS : Bool -> String
boolS b =
    if b then
        "True"

    else
        "False"


lines : List String
lines =
    [ String.fromInt (add 1 2)
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( Debug.log (String.join "\n" lines) (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
