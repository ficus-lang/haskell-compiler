module KLazyMove exposing (main)

-- KEYED-1: unique keys. "b" is under Html.lazy, and one update moves it and changes its element: Elm puts the old element at the
-- new place (the redraw's node is lost in the thunk's patch).

import Browser
import Html exposing (Html, li, p, text)
import Html.Keyed as Keyed
import Html.Lazy exposing (lazy)
import Keyed1 exposing (page)


main : Keyed1.Program
main =
    Browser.element
        { init = \_ -> ( 0, Cmd.none )
        , update = \_ n -> ( n + 1, Cmd.none )
        , view = page picture
        , subscriptions = \_ -> Sub.none
        }


picture : Int -> Html ()
picture n =
    Keyed.node "ul"
        []
        (if modBy 2 n == 0 then
            [ ( "a", li [] [ text "a" ] ), ( "b", lazy item n ) ]

         else
            [ ( "b", lazy item n ), ( "a", li [] [ text "a" ] ) ]
        )


item : Int -> Html msg
item n =
    if modBy 2 n == 0 then
        li [] [ text (String.fromInt n) ]

    else
        p [] [ text (String.fromInt n) ]
