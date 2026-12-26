module DomAttrsProps exposing (main)

import Html exposing (..)
import Html.Attributes exposing (..)
import Json.Encode as E


main : Html msg
main =
    div [ id "root-id", class "a", class "b", title "t1", lang "en", dir "ltr", tabindex 3, hidden False, accesskey 'k' ]
        [ a [ href "https://example.com/?a=1&b=2", target "_blank", download "f.txt", hreflang "en", rel "noopener", id "lnk" ] [ text "link" ]
        , img [ src "pic.png", alt "a picture", width 10, height 20, ismap True, usemap "#m" ] []
        , input [ type_ "text", value "typed", placeholder "ph", name "n", disabled True, readonly True, required True, autofocus True, maxlength 5, minlength 1, size 7 ] []
        , input [ type_ "hidden", value "hv" ] []
        , input [ type_ "checkbox", checked True, value "on" ] []
        , input [ type_ "checkbox", value "yes" ] []
        , input [ type_ "number", Html.Attributes.min "0", Html.Attributes.max "9", step "2", multiple True, pattern "[0-9]", accept "x" ] []
        , input [ value "before type", type_ "submit" ] []
        , input [ value "x", type_ "hidden", type_ "text" ] []
        , input [ type_ "text", autocomplete False, value "" ] []
        , button [ type_ "button", value "bv", disabled False ] [ text "b" ]
        , select [ multiple True, required True, autofocus True ] [ option [ value "o1", selected True ] [ text "One" ], option [ value "" ] [ text "Empty" ] ]
        , label [ for "inp" ] [ text "label" ]
        , textarea [ cols 20, rows 3, wrap "hard", placeholder "ta", value "ignored" ] [ text "inside" ]
        , Html.form [ action "/go", method "post", enctype "multipart/form-data", novalidate True, acceptCharset "utf-8" ] []
        , ol [ start 3, reversed True ] [ li [ value "7" ] [ text "x" ] ]
        , table [] [ colgroup [] [ col [ property "span" (E.int 2) ] [] ], tr [] [ td [ colspan 2, rowspan 1, headers "h", scope "row" ] [ text "c" ] ] ]
        , video [ autoplay True, controls True, loop True, preload "auto", poster "p.png", src "v.mp4" ] [ track [ default True, kind "subtitles", srclang "en", property "label" (E.string "English"), src "t.vtt" ] [] ]
        , iframe [ srcdoc "<p>hi</p>", name "fr" ] []
        , blockquote [ Html.Attributes.cite "http://c" ] [ text "q" ]
        , Html.map never (div [ property "title" (E.bool True), property "id" (E.int 42), property "unknownProp" (E.string "x") ] [])
        , div [ property "className" (E.string "p1"), property "className" (E.string "p2"), attribute "class" "a1", attribute "class" "a2" ] []
        , div [ title "first", attribute "title" "second" ] []
        , div [ attribute "title" "first", title "second" ] []
        , div [ attribute "data-Mixed-Case" "1", attribute "aria-label" "lbl", attribute "draggable" "true", contextmenu "m", itemprop "ip" ] []
        , div [ property "hidden" (E.bool True), property "tabIndex" (E.string "v") ] []
        , div [ property "title" E.null, property "lang" (E.list E.int [ 1, 2 ]), property "dir" (E.object []) ] []
        , div [ property "title" (E.float 1.5), property "lang" (E.float 1.0e21), property "accessKey" (E.float 0.1) ] []
        , div [ property "className" (E.int 0), property "className" (E.string "after-zero") ] []
        , div [ property "id" (E.string "first"), property "id" (E.string "second") ] []
        ]
