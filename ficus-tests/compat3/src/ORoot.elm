module ORoot exposing (main)

-- an extension adds an element after the program's own children of its root (Elm copes: equal to Elm)

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onClick)


main : Program () Int ()
main =
    Browser.element { init = \_ -> ( 1, Cmd.none ), update = \_ m -> ( m + 1, Cmd.none ), view = view, subscriptions = \_ -> Sub.none }


view : Int -> Html ()
view n =
    div [ class "root" ] (button [ id "b", onClick () ] [ text "+" ] :: List.map (\i -> p [] [ text (String.fromInt i) ]) (List.range 1 n))
