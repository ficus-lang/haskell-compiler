module KProto exposing (main)

-- KEYED-JS: KFuzz with the key __proto__, for which the object `changes` of Elm's keyed diff has a value before any key is stored

import Browser
import KFuzz exposing (Flags, Model, Msg)


main : Program Flags Model Msg
main =
    Browser.element
        { init = \f -> ( KFuzz.start { f | keys = more f.keys }, Cmd.none )
        , update = \msg m -> ( KFuzz.update msg m, Cmd.none )
        , view = KFuzz.view
        , subscriptions = \_ -> Sub.none
        }


more : Int -> Int
more keys =
    if keys < 0 then
        keys - 100

    else
        keys + 100
