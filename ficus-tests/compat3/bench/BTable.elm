port module BTable exposing (main)

-- COMPAT-3 bench: a 1,000-row table updated 1,000 times (each frame: one cell in every tenth row, and the selected row's class)

import Browser
import Browser.Events
import Html exposing (..)
import Html.Attributes exposing (..)


port done : Int -> Cmd msg


main : Program () Int Float
main =
    Browser.element
        { init = \_ -> ( 0, Cmd.none )
        , update = \_ n -> ( n + 1, if n + 1 == 1000 then done (n + 1) else Cmd.none )
        , view = view
        , subscriptions = \n -> if n < 1000 then Browser.Events.onAnimationFrameDelta identity else Sub.none
        }


view : Int -> Html Float
view n =
    table []
        [ tbody [] (List.map (row n) (List.range 0 999)) ]


row : Int -> Int -> Html Float
row n i =
    tr [ class (if i == modBy 1000 n then "sel" else "") ]
        [ td [] [ text (String.fromInt i) ]
        , td [] [ text ("row " ++ String.fromInt i) ]
        , td [] [ text (String.fromInt (if modBy 10 (i + n) == 0 then i * 7 + n else i * 7)) ]
        , td [] [ text "x" ]
        ]
