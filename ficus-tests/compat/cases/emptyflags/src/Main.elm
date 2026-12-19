module Main exposing (main)

import Browser
import Html


main : Program {} () ()
main =
    Browser.element
        { init = \_ -> ( (), Cmd.none )
        , update = \_ _ -> ( (), Cmd.none )
        , subscriptions = \_ -> Sub.none
        , view = \_ -> Html.text "started"
        }
