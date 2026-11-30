module DomEmpty exposing (main)

import Html exposing (..)
import Html.Attributes exposing (..)


main : Html msg
main =
    div []
        [ text ""
        , div [] []
        , span [] [ text "", text "" ]
        , p [ title "" ] [ text "" ]
        , div [ class "" ] []
        , div [ attribute "data-empty" "" ] []
        , text ""
        ]
