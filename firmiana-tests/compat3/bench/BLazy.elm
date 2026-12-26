port module BLazy exposing (main)

-- KEYED-JS bench: 1,000 rows under Html.lazy2, every one of them changed in each of 1,000 frames (a thunk patch per row)

import Browser
import Browser.Events
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Lazy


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
        [ tbody [] (List.map (Html.Lazy.lazy2 row n) (List.range 0 999)) ]


row : Int -> Int -> Html Float
row n i =
    tr [ class (if i == modBy 1000 n then "sel" else "") ]
        [ td [] [ text (String.fromInt i) ]
        , td [] [ text ("row " ++ String.fromInt i) ]
        , td [] [ text (String.fromInt (i * 7 + n)) ]
        , td [] [ text "x" ]
        ]
