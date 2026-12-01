module DomLazy exposing (main)

import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Lazy exposing (..)


type alias Point =
    { x : Int, y : Float }


viewInt : Int -> Html msg
viewInt n =
    span [] [ text (String.fromInt n) ]


viewTwo : String -> Point -> Html msg
viewTwo s p =
    span [ title s ] [ text (String.fromInt p.x ++ "," ++ String.fromFloat p.y) ]


viewThree : List Int -> ( Int, String ) -> Bool -> Html msg
viewThree xs ( a, b ) flag =
    ul [ classList [ ( "on", flag ) ] ] (List.map (\x -> li [] [ text (String.fromInt (x + a) ++ b) ]) xs)


viewMany : Int -> Int -> Int -> Int -> Int -> Int -> Int -> Char -> Html msg
viewMany a b c d e f g h =
    text (String.fromInt (a + b + c + d + e + f + g) ++ String.fromChar h)


main : Html msg
main =
    div []
        [ lazy viewInt 7
        , lazy2 viewTwo "two" { x = 1, y = 2.5 }
        , lazy3 viewThree [ 1, 2, 3 ] ( 10, "!" ) True
        , lazy8 viewMany 1 2 3 4 5 6 7 'z'
        , div [] [ lazy (\s -> text s) "in a lambda", lazy viewInt 8 ]
        ]
