module KLazyRoot exposing (main)

-- KEYED-1: the whole view is under Html.lazy and its element changes with each update: Elm draws the first change, loses the new
-- root (the redraw's node is lost in the thunk's patch), and no later update reaches the page.

import Browser
import Html exposing (Html, div, section, text)
import Html.Lazy exposing (lazy)
import Keyed1 exposing (page)


main : Keyed1.Program
main =
    Browser.element
        { init = \_ -> ( 0, Cmd.none )
        , update = \_ n -> ( n + 1, Cmd.none )
        , view = lazy root
        , subscriptions = \_ -> Sub.none
        }


root : Int -> Html ()
root n =
    (if modBy 2 n == 0 then
        div

     else
        section
    )
        []
        [ page (\i -> text (String.fromInt i)) n ]
