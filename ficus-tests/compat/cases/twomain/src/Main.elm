module Main exposing (main)

import Browser
import Html


studio toText field =
    Browser.element
        { init = \() -> ( field, Cmd.none )
        , update = keep field
        , view = \m -> Html.text (toText m)
        , subscriptions = \_ -> Sub.none
        }


keep field msg model =
    ( field, Cmd.none )


main =
    let
        _ =
            studio Debug.toString "unused"
    in
    Browser.element
        { init = \() -> ( 0, Cmd.none )
        , update = \_ n -> ( n + 1, Cmd.none )
        , view = \n -> Html.text (String.fromInt n)
        , subscriptions = \_ -> Sub.none
        }
