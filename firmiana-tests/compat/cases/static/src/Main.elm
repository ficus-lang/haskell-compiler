module Main exposing (main)

-- COMPAT-a P: a static view in a page is drawn into the DOM.

import Html exposing (Html, button, div, h1, li, text, ul)
import Html.Attributes exposing (class, id, style)
import Html.Events exposing (onClick)


item : Int -> Html msg
item n =
    li [ class "item" ] [ text (String.fromInt (n * n)) ]


main : Html ()
main =
    div [ id "root", style "color" "red" ]
        [ h1 [] [ text "static" ]
        , ul [] (List.map item (List.range 1 4))
        , button [ id "b", onClick () ] [ text "ignored" ]
        ]
