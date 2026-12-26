module DomUnicode exposing (main)

import Html exposing (..)
import Html.Attributes exposing (..)


main : Html msg
main =
    div [ title "é 中文 😀", attribute "data-ü" "ñ" ]
        [ text "Grüße, 世界! 😀👍🏽 e\u{0301} \u{202E}rtl\u{202C} \u{00A0}nbsp\u{00A0}"
        , p [ lang "zh" ] [ text "中文字符" ]
        , span [] [ text "\u{FEFF}bom \u{2028}ls \u{0000}nul" ]
        , span [ class "Ünïcödé" ] [ text "𝄞 music" ]
        ]
