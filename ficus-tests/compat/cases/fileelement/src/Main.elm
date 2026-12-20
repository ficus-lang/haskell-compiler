module Main exposing (main)

import Browser
import File exposing (File)
import Html exposing (div, input, text)
import Html.Attributes exposing (id, type_)
import Html.Events exposing (on)
import Json.Decode as D


main =
    Browser.element
        { init = \() -> ( 0, Cmd.none )
        , view = \n -> div [] [ input [ id "f", type_ "file", on "change" (D.map List.length (D.at [ "target", "files" ] (D.list File.decoder))) ] [], text (String.fromInt n) ]
        , update = \k n -> ( n + k + 1, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
