module BLazy exposing (main)

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Lazy exposing (lazy, lazy2, lazy3)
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

-- Html.Lazy: hits (same arguments, records compared field by field) and misses; a thunk at the root of a subtree that is redrawn


type alias Cfg =
    { name : String, size : Int }


view : Int -> Html Msg
view n =
    div []
        [ lazy viewCount (n // 3)
        , lazy2 viewCfg { name = "fixed", size = 2 } (n // 2)
        , lazy2 viewCfg { name = pick n [ "a", "a", "b" ] "", size = n // 4 } 1
        , lazy3 viewThree "s" (n // 2) (modBy 3 n == 0)
        , if modBy 4 n == 0 then lazy viewCount n else div [] [ text "no thunk" ]
        ]


viewCount : Int -> Html Msg
viewCount k =
    span [ class ("c" ++ String.fromInt k) ] (List.map (\i -> text (String.fromInt i)) (List.range 0 k))


viewCfg : Cfg -> Int -> Html Msg
viewCfg c k =
    p [ title c.name ] [ text (c.name ++ ":" ++ String.fromInt (c.size + k)) ]


viewThree : String -> Int -> Bool -> Html Msg
viewThree s k b =
    em [] [ text (s ++ String.fromInt k ++ (if b then "!" else "?")) ]
