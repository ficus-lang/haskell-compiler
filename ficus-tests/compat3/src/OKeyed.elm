module OKeyed exposing (main)

-- a translator changes the text of one item of a keyed list, then the program reverses the list

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onClick)
import Html.Keyed


main : Program () Int ()
main =
    Browser.sandbox { init = 0, update = \_ m -> m + 1, view = view }


view : Int -> Html ()
view n =
    let
        ks =
            List.range 1 5

        items =
            if modBy 2 n == 1 then
                List.reverse ks

            else
                ks
    in
    div []
        [ Html.Keyed.ul [ id "list" ] (List.map (\k -> ( String.fromInt k, li [ id ("k" ++ String.fromInt k) ] [ text ("item " ++ String.fromInt k ++ "/" ++ String.fromInt n) ] )) items)
        , button [ id "b", onClick () ] [ text "+" ]
        ]
