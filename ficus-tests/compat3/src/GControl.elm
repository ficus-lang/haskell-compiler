module GControl exposing (main)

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
    div [ class ("d" ++ String.fromInt n) ]
        [ button [ id "b", onClick () ] [ text "+" ]
        , Svg.svg [ Svg.Attributes.class ("s" ++ String.fromInt n) ] [ Svg.use [ Svg.Attributes.class "u" ] [] ]
        , input [ type_ (if n == 1 then "checkbox" else "text"), value (String.fromInt n), attribute "data-n" (String.fromInt n) ] []
        , label [ for ("f" ++ String.fromInt n), title "t" ] [ text (String.fromInt n) ]
        ]
