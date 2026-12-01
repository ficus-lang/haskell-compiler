module DomStyles exposing (main)

import Html exposing (..)
import Html.Attributes exposing (..)


main : Html msg
main =
    div [ style "color" "red", style "backgroundColor" "blue", style "font-size" "12px" ]
        [ div [ style "color" "red", style "color" "green" ] [ text "repeated key" ]
        , div [ style "color" "" ] [ text "empty only" ]
        , div [ style "margin" "4px", style "color" "" ] [ text "set then empty" ]
        , div [ id "i", style "display" "block", title "t", style "textAlign" "center" ] [ text "order" ]
        , span [ style "border" "1px solid red", style "padding" "4px 8px" ] []
        , p [ style "width" "10px", style "height" "50%", style "font-weight" "bold" ] []
        , p [ style "zIndex" "2", style "position" "absolute", style "top" "1px" ] []
        ]
