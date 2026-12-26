module DomXss exposing (main)

import Html exposing (..)
import Html.Attributes exposing (..)
import Json.Encode as E
import VirtualDom


main : Html msg
main =
    div []
        [ Html.node "script" [] [ text "alert(1)" ]
        , Html.node "SCRIPT" [ class "upper" ] [ text "x" ]
        , VirtualDom.node "script" [] [ VirtualDom.text "checked by VirtualDom.node" ]
        , VirtualDom.node "Script" [] []
        , VirtualDom.nodeNS "http://www.w3.org/2000/svg" "svg:script" [] []
        , a [ href "javascript:alert(1)" ] [ text "js href" ]
        , a [ href "  JaVa\tScRiPt:alert(1)" ] [ text "spaced js href" ]
        , a [ href "\u{0001}javascript:x" ] [ text "control char" ]
        , a [ href "https://ok" ] [ text "fine" ]
        , img [ src "data:text/html,<b>x</b>" ] []
        , img [ src "data:image/png;base64,AAAA" ] []
        , div [ VirtualDom.attribute "onclick" "alert(1)", VirtualDom.attribute "ONMOUSEOVER" "x", VirtualDom.attribute "formAction" "y", VirtualDom.attribute "title" "javascript:alert(1)" ] []
        , div [ attribute "onclick" "direct kernel: not checked" ] []
        , div [ VirtualDom.property "innerHTML" (E.string "<b>no</b>"), VirtualDom.property "title" (E.string "javascript:t") ] []
        , div [ VirtualDom.property "title" (E.list E.string [ "javascript:a", "b" ]) ] []
        , div [ VirtualDom.attributeNS "http://www.w3.org/1999/xlink" "xlink:href" "javascript:alert(1)" ] []
        , Html.node "style" [] [ text "p > a { color: red } & raw" ]
        , Html.node "xmp" [] [ text "<raw>" ]
        ]
