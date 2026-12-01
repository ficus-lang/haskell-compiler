module DomVoid exposing (main)

import Html exposing (..)
import Html.Attributes exposing (..)


main : Html msg
main =
    div []
        [ br [] []
        , hr [ class "rule" ] []
        , img [ src "a.png" ] []
        , input [] []
        , Html.node "wbr" [] []
        , Html.node "meta" [ name "x" ] []
        , Html.node "link" [ rel "stylesheet", href "s.css" ] []
        , Html.node "area" [ shape "rect", coords "1,2,3,4", href "#" ] []
        , Html.node "source" [ src "s.ogg" ] []
        , Html.node "embed" [ src "e.swf" ] []
        , Html.node "br" [] [ text "children of a void element are not serialized" ]
        , Html.node "template" [] [ b [] [ text "template children" ] ]
        , table [] [ colgroup [] [ col [] [] ], tr [] [ td [] [] ] ]
        ]
