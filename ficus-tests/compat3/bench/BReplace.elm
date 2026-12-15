port module BReplace exposing (main)

-- KEYED-JS bench: a keyed list of 1,000 items, every second one replaced by an item with a new key in each of 1,000 frames (each
-- goes through the keyed diff's branch "remove x, insert y")

import Browser
import Browser.Events
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Keyed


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
    Html.Keyed.ul [] (List.map (item n) (List.range 0 999))


item : Int -> Int -> ( String, Html Float )
item n i =
    let
        key =
            if modBy 2 i == 0 then
                String.fromInt i

            else
                String.fromInt i ++ "n" ++ String.fromInt n
    in
    ( key, li [ class "item" ] [ text ("item " ++ String.fromInt i) ] )
