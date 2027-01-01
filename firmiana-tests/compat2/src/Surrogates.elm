port module Surrogates exposing (main)

-- elm/compiler#2366: Char literals that are half of a surrogate pair, as expressions and as patterns


port go : (() -> msg) -> Sub msg


port out : String -> Cmd msg


low : Char
low =
    '\u{DC00}'


name : Char -> String
name char =
    case char of
        '\u{D83D}' ->
            "high"

        '\u{DC00}' ->
            "low"

        _ ->
            "other"


results : List String
results =
    [ String.join " " (List.map (String.fromInt << Char.toCode) [ low, '\u{dabc}', '\u{DFFF}', '\u{D7FF}', '\u{E000}' ])
    , String.join " " (List.map name [ low, Char.fromCode 0xDC00, Char.fromCode 0xD83D, Char.fromCode 0xDC01, 'a' ])
    , String.filter (\c -> not ('\u{D800}' <= c && c <= '\u{DFFF}')) (String.left 3 "ab😀")
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( (), Cmd.none )
        , update = \_ m -> ( m, out (String.join "\n" results) )
        , subscriptions = \_ -> go identity
        }
