module BRedraw exposing (main)

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Keyed as Keyed
import Svg
import Svg.Attributes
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

-- redraw: tag change, namespace change (html <-> svg), text <-> element, NODE -> KEYED (dekeyed diff), KEYED -> NODE (redraw)


view : Int -> Html Msg
view n =
    div []
        [ (if modBy 2 n == 0 then div else p) [ class "x" ] [ text "tag" ]
        , if modBy 3 n == 0 then Svg.svg [ Svg.Attributes.width "10" ] [ Svg.circle [ Svg.Attributes.r "3" ] [] ] else div [ class "notsvg" ] [ text "html" ]
        , if modBy 2 n == 1 then Keyed.node "ul" [] [ ( "a", li [] [ text "ka" ] ), ( "b", li [] [ text "kb" ] ) ] else ul [] [ li [] [ text "a" ], li [] [ text "b" ], li [] [ text "c" ] ]
        , if n > 4 then text "now text" else em [] [ text "elem" ]
        ]
