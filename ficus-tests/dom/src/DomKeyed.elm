module DomKeyed exposing (main)

import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Keyed as Keyed


row : Int -> ( String, Html msg )
row i =
    ( "k" ++ String.fromInt i, li [ class "row" ] [ text ("row " ++ String.fromInt i) ] )


main : Html msg
main =
    div []
        [ Keyed.ul [ id "list" ] (List.map row (List.range 1 4))
        , Keyed.ol [] []
        , Keyed.node "section" [ class "k" ] [ ( "a", text "keyed text" ), ( "b", Keyed.node "div" [] [ ( "c", span [] [ text "nested" ] ) ] ) ]
        , Keyed.node "script" [] [ ( "s", text "keyed script becomes p" ) ]
        ]
