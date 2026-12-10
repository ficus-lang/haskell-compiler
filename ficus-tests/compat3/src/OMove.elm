module OMove exposing (main)

-- an extension moves an item from one list of the program to another

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onClick)


main : Program () Int ()
main =
    Browser.sandbox { init = 0, update = \_ m -> m + 1, view = view }


view : Int -> Html ()
view n =
    div []
        [ ul [ id "one" ] [ li [ id "a" ] [ text ("a" ++ String.fromInt n) ], li [] [ text ("b" ++ String.fromInt n) ], li [] [ text "c" ] ]
        , ul [ id "two" ] [ li [] [ text ("x" ++ String.fromInt n) ], li [] [ text "y" ] ]
        , button [ id "b", onClick () ] [ text "+" ]
        ]
