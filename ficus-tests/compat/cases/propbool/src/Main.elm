module Main exposing (main)

import Html exposing (input)
import Html.Attributes exposing (property)
import Json.Encode


main =
    input [ property "disabled" (Json.Encode.bool True) ] []
