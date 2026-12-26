module BXss exposing (main)

-- elm/virtual-dom 1.0.6's rules, followed by Firmiana always: "svg:script" and other ...:script tags, leading control characters
-- before javascript:, the property __proto__; and the 1.0.5 ones, in a program that changes them

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Json.Encode
import Svg
import Time
import VirtualDom


type Msg
    = Tick Time.Posix


main : Program () Int Msg
main =
    Browser.element
        { init = \_ -> ( 0, Cmd.none )
        , update = \_ n -> ( n + 1, Cmd.none )
        , view = view
        , subscriptions = \n -> if n < 4 then Time.every 100 Tick else Sub.none
        }


view : Int -> Html Msg
view n =
    div []
        [ VirtualDom.node (if modBy 2 n == 0 then "svg:script" else "x:SCRIPT") [] [ text "a" ]
        , VirtualDom.nodeNS "http://www.w3.org/2000/svg" "svg:script" [] [ text "b" ]
        , Html.node "script" [] [ text "c" ]
        , a [ href (if modBy 2 n == 0 then "\u{0001}javascript:alert(1)" else "\u{0000} \t javascript:x") ] [ text "l1" ]
        , a [ href " java\nscript:y" ] [ text "l2" ]
        , iframe [ src "\u{001F}data:text/html,<b>x</b>" ] []
        , div [ property "__proto__" (Json.Encode.string "p"), property "innerHTML" (Json.Encode.string "<i>i</i>") ] []
        , div [ attribute "onclick" "x()", attribute "formAction" "f", attribute "data-ok" "1" ] []
        , a [ VirtualDom.attributeNS "http://www.w3.org/1999/xlink" "xlink:href" (if n > 1 then "\u{0008}javascript:z" else "ok") ] []
        ]
