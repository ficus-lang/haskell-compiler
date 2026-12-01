module BMap exposing (main)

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
        , subscriptions = \n -> if n < 9 then Time.every 100 Tick else Sub.none
        }


pick : Int -> List a -> a -> a
pick n xs d =
    case List.drop (modBy (Basics.max 1 (List.length xs)) n) xs of
        x :: _ -> x
        [] -> d

-- Html.map: taggers that stay, change (a tagger patch: no DOM change), nest deeper (a redraw), and the nodes below them


type Inner
    = Inner Int


view : Int -> Html Msg
view n =
    div []
        [ Html.map (\_ -> Tick (Time.millisToPosix 0)) (inner n)
        , if modBy 2 n == 0 then Html.map (always (Tick (Time.millisToPosix 1))) (Html.map Inner (innerI n)) else Html.map (always (Tick (Time.millisToPosix 2))) (innerI n |> Html.map Inner |> Html.map identity)
        , Html.map (pick n [ always (Tick (Time.millisToPosix 3)), \_ -> Tick (Time.millisToPosix 4) ] (always (Tick (Time.millisToPosix 5)))) (span [] [ text (String.fromInt n) ])
        ]


inner : Int -> Html Int
inner n =
    ul [] (List.map (\i -> li [] [ text (String.fromInt i) ]) (List.range 1 (modBy 4 n)))


innerI : Int -> Html Int
innerI n =
    b [ class ("m" ++ String.fromInt n) ] [ text "mapped" ]
