module G2032 exposing (main)

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onClick)
import Svg
import Svg.Attributes


main : Program () Int ()
main =
    Browser.sandbox { init = 0, update = \_ m -> m + 1, view = view }


view : Int -> Html ()
view n =
    div [] [ button [ id "b", onClick () ] [ text "+" ], Svg.svg [] [ Svg.use [ Svg.Attributes.class ("c" ++ String.fromInt n) ] [] ] ]
