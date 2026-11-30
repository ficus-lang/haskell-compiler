module DomBig exposing (main)

import Html exposing (..)
import Html.Attributes exposing (..)


cell : Int -> Int -> Html msg
cell r c =
    td [ class (if modBy 2 (r + c) == 0 then "even" else "odd"), style "width" (String.fromInt c ++ "px") ] [ text (String.fromInt (r * c)) ]


nest : Int -> Html msg
nest n =
    if n == 0 then
        text "bottom"

    else
        div [ class ("d" ++ String.fromInt n) ] [ nest (n - 1) ]


main : Html msg
main =
    div []
        [ table [] (List.map (\r -> tr [] (List.map (cell r) (List.range 1 30))) (List.range 1 60))
        , nest 300
        ]
