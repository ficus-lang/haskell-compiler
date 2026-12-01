module DomTextEscape exposing (main)

import Html exposing (..)
import Html.Attributes exposing (..)


main : Html msg
main =
    div [ title "a<b>&c\"d'e\u{00A0}f" ]
        [ text "a<b>&c\"d'e\u{00A0}f"
        , text "&amp; &lt; &#39; are not entities here"
        , p [ attribute "data-x" "<script>alert(1)</script>" ] [ text "<script>alert(1)</script>" ]
        , span [] [ text "tab\tnew\nline  two  spaces" ]
        , pre [] [ text "\nleading newline" ]
        , textarea [] [ text "\nraw < & > text" ]
        ]
