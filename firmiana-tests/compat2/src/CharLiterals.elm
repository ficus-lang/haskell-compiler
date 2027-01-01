port module CharLiterals exposing (main)

-- Char literals that Firmiana writes as Elm does: U+2028 and U+2029 (raw), escapes, and the code points beside the surrogates


port go : (() -> msg) -> Sub msg


port out : String -> Cmd msg


name : Char -> Int
name char =
    case char of
        '\u{2028}' ->
            1

        '\u{2029}' ->
            2

        '\n' ->
            3

        '\'' ->
            4

        'é' ->
            5

        '😀' ->
            6

        '\u{D7FF}' ->
            7

        '\u{E000}' ->
            8

        _ ->
            9


all : List Char
all =
    [ '\u{2028}', '\u{2029}', '\n', '\'', 'é', '😀', '\u{D7FF}', '\u{E000}', 'a', '"', '\\', '\t', '\u{0000}', '\u{001F}', '\u{007F}', '\u{FFFF}', '\u{10FFFF}' ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( (), Cmd.none )
        , update = \_ m -> ( m, out (String.join " " (List.map (String.fromInt << name) all)) )
        , subscriptions = \_ -> go identity
        }
