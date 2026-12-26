module KStale exposing (main)

-- KEYED-1, the smallest case of a duplicate key that Elm draws wrongly: from a q a to r a s, Elm's keyed diff compares the old
-- keys with a stale yNextKey ("a", from the step before) at the last new child, keeps the second old "a" and leaves r a s a.

import Browser
import Html exposing (Html, li, text)
import Html.Keyed as Keyed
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
    Keyed.node "ul" [] (List.map (\k -> ( k, li [] [ text (k ++ String.fromInt n) ] )) (keys (modBy 3 n)))


keys : Int -> List String
keys n =
    case n of
        0 ->
            [ "a", "q", "a" ]

        1 ->
            [ "r", "a", "s" ]

        _ ->
            [ "a" ]
