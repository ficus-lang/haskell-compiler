port module BUnicode exposing (main)

-- FIX-bom: strings that start with U+FEFF keep it (flags, ports both ways, text, attributes, keys), as in Elm

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Keyed as Keyed


port toJs : { s : String, n : Int } -> Cmd msg


port fromJs : (String -> msg) -> Sub msg


main : Program String String String
main =
    Browser.element
        { init = \s -> ( s, out s )
        , update = \s _ -> ( s, out s )
        , view = view
        , subscriptions = \_ -> fromJs identity
        }


out : String -> Cmd msg
out s =
    toJs { s = s, n = String.length s }


view : String -> Html msg
view s =
    div [ title ("\u{FEFF}é 中文 😀 " ++ s), attribute "data-ü" "\u{FEFF}ñ" ]
        [ text s
        , text "\u{FEFF}"
        , span [] [ text "\u{FEFF}bom \u{2028}ls \u{0000}nul" ]
        , span [ class "\u{FEFF}Ünïcödé", attribute "data-n" (String.fromInt (String.length s)) ] [ text "𝄞 music" ]
        , Keyed.ul [] [ ( "\u{FEFF}k", li [] [ text ("\u{FEFF}\u{FEFF}" ++ s) ] ) ]
        ]
