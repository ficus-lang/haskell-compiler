module DomNested exposing (main)

import Html exposing (..)
import Html.Attributes exposing (..)


item : Int -> Html msg
item i =
    li [] [ text ("item " ++ String.fromInt i), span [] [ text "!" ] ]


main : Html msg
main =
    div []
        [ h1 [] [ text "Title" ]
        , p [] [ text "Some ", b [] [ text "bold" ], text " and ", i [] [ text "italic" ], text " text." ]
        , ul [] (List.map item (List.range 1 5))
        , section [] [ article [] [ header [] [ h2 [] [ text "Sub" ] ], footer [] [] ] ]
        , table []
            [ thead [] [ tr [] [ th [] [ text "a" ], th [] [ text "b" ] ] ]
            , tbody [] [ tr [] [ td [] [ text "1" ], td [] [ text "2" ] ] ]
            ]
        , Html.node "custom-element" [] [ text "custom" ]
        , Html.node "DIV" [] [ text "upper case tag" ]
        ]
