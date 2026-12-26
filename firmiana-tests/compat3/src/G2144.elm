module G2144 exposing (main)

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
    div [] [ button [ id "b", onClick () ] [ text "+" ], div [ attribute "" "", attribute (if n == 1 then "a b" else "data-n") (String.fromInt n) ] [ text "hello" ] ]
