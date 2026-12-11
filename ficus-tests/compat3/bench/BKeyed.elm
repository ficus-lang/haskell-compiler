port module BKeyed exposing (main)

-- COMPAT-3 bench: a keyed list of 1,000 items reordered 1,000 times (even frames: the first item to the end; odd frames: items
-- 1 and 998 swapped)

import Array
import Browser
import Browser.Events
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Keyed


port done : Int -> Cmd msg


type alias Model =
    { n : Int, order : List Int }


main : Program () Model Float
main =
    Browser.element
        { init = \_ -> ( { n = 0, order = List.range 0 999 }, Cmd.none )
        , update = \_ m -> ( { n = m.n + 1, order = step m.n m.order }, if m.n + 1 == 1000 then done (m.n + 1) else Cmd.none )
        , view = view
        , subscriptions = \m -> if m.n < 1000 then Browser.Events.onAnimationFrameDelta identity else Sub.none
        }


step : Int -> List Int -> List Int
step n order =
    if modBy 2 n == 0 then
        List.drop 1 order ++ List.take 1 order

    else
        let
            a =
                Array.fromList order

            get i =
                Maybe.withDefault 0 (Array.get i a)
        in
        Array.toList (Array.set 1 (get 998) (Array.set 998 (get 1) a))


view : Model -> Html Float
view m =
    Html.Keyed.ul [] (List.map (\k -> ( String.fromInt k, li [ class "item" ] [ text ("item " ++ String.fromInt k) ] )) m.order)
