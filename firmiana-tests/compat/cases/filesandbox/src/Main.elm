module Main exposing (main)

import Browser
import File exposing (File)
import Html exposing (div, input, text)
import Html.Attributes exposing (id, type_)
import Html.Events exposing (on)
import Json.Decode as D


main =
    Browser.sandbox
        { init = "none"
        , view = \m -> div [] [ input [ id "f", type_ "file", on "change" (D.map Got (D.at [ "target", "files" ] (D.list File.decoder))) ] [], text m ]
        , update = \(Got fs) _ -> String.join "," (List.map File.name fs) ++ " (" ++ String.fromInt (List.length fs) ++ ")"
        }


type Msg
    = Got (List File)
