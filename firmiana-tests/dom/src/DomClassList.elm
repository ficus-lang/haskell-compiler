module DomClassList exposing (main)

import Html exposing (..)
import Html.Attributes exposing (..)


main : Html msg
main =
    div []
        [ div [ classList [ ( "a", True ), ( "b", False ), ( "c", True ) ] ] []
        , div [ classList [ ( "x", False ) ] ] []
        , div [ classList [] ] []
        , div [ class "base", classList [ ( "on", True ), ( "off", False ) ], class "last" ] []
        , div [ class "", class "after-empty" ] []
        , div [ class "first", class "" ] []
        , div [ classList [ ( "a b", True ), ( "c", True ) ] ] []
        ]
