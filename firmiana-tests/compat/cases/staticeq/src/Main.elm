module Main exposing (main)

-- `==` and `/=` at a type holding the free `msg` of a static view (elm-ui's Element.table compares `Element msg` with
-- `Empty`): `msg` is keyed by its exact type, also in `main`.

import Html exposing (Html, div, li, text, ul)


type Cell msg
    = Empty
    | Label String
    | Pressable (List msg) (Cell msg)


header : List (Cell msg) -> Html msg
header cells =
    if List.all ((==) Empty) cells then
        text "no header"

    else
        ul [] (List.map (\c -> li [] [ text (show c) ]) cells)


show : Cell msg -> String
show cell =
    case cell of
        Empty ->
            "empty"

        Label s ->
            s

        Pressable _ inner ->
            "press " ++ show inner


compared : Cell msg -> Cell msg -> String
compared a b =
    if a == b then
        "same"

    else if a /= Empty then
        "different, not empty"

    else
        "different, empty"


main : Html msg
main =
    div []
        [ header [ Empty, Empty ]
        , header [ Empty, Label "name", Pressable [] (Label "age") ]
        , text (compared (Pressable [] (Label "a")) (Pressable [] (Label "a")))
        , text "; "
        , text (compared (Label "a") (Label "b"))
        , text "; "
        , text (compared Empty (Label "b"))
        , text (if Just [ Pressable [] Empty ] == Nothing then "; nothing" else "; just")
        ]
