module OInsert exposing (main)

-- a password manager puts its own element at the start of a form (and one at its end)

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
        [ Html.form [ id "f" ]
            [ input [ id "u", value ("user" ++ String.fromInt n), class (if n > 0 then "ok" else "new") ] []
            , input [ id "p", type_ "password", class ("p" ++ String.fromInt n) ] []
            , span [ id "hint" ] [ text ("tries " ++ String.fromInt n) ]
            ]
        , button [ id "b", onClick () ] [ text "+" ]
        ]
