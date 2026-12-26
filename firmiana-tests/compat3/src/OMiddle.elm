module OMiddle exposing (main)

-- an extension puts an element between two items of a list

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
        [ ul [ id "list" ] (List.map (\i -> li [ id ("i" ++ String.fromInt i), class ("c" ++ String.fromInt (n + i)) ] [ text (String.fromInt (n * i)) ]) (List.range 1 3 ++ List.range 4 (3 + n)))
        , button [ id "b", onClick () ] [ text "+" ]
        ]
