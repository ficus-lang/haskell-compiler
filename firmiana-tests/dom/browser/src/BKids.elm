module BKids exposing (main)

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Time


type Msg
    = Tick Time.Posix


main : Program () Int Msg
main =
    Browser.element
        { init = \_ -> ( 0, Cmd.none )
        , update = \_ n -> ( n + 1, Cmd.none )
        , view = view
        , subscriptions = \n -> if n < 11 then Time.every 100 Tick else Sub.none
        }


pick : Int -> List a -> a -> a
pick n xs d =
    case List.drop (modBy (Basics.max 1 (List.length xs)) n) xs of
        x :: _ -> x
        [] -> d

-- unkeyed children: append, remove-last, nested changes


view : Int -> Html Msg
view n =
    let
        k = pick n [ 0, 3, 5, 2, 2, 7, 0, 1, 4, 6, 3, 0 ] 0
    in
    div []
        [ ul [] (List.map (\i -> li [ class ("c" ++ String.fromInt (modBy 3 (i + n))) ] [ text (String.fromInt i) ]) (List.range 1 k))
        , div [] (List.map (\i -> div [] (List.map (\j -> span [] [ text (String.fromInt (i * j)) ]) (List.range 1 (modBy 4 (i + n))))) (List.range 1 (modBy 5 n)))
        ]
