module Lexer exposing (main)

{-| STR-2: a small lexer as an Elm programmer writes it. It keeps a position in the text, reads the character there, and goes on by 2
after a character above U+FFFF (two UTF-16 units) and by 1 after any other. Each token is cut out of the text by its two positions. The
output must be equal to Elm's, on C and on WASM.
-}


type alias Token =
    { kind : String, from : Int, to : Int }


charAt : Int -> String -> Maybe Char
charAt pos src =
    Maybe.map Tuple.first (String.uncons (String.slice pos (pos + 2) src))


size : Char -> Int
size c =
    if Char.toCode c > 0xFFFF then
        2

    else
        1


kindOf : Char -> String
kindOf c =
    if Char.isDigit c then
        "number"

    else if Char.isAlpha c || Char.toCode c > 0x7F && Char.toCode c < 0x2000 then
        "name"

    else if c == ' ' || c == '\n' then
        "space"

    else if c == '"' then
        "string"

    else if Char.toCode c > 0xFFFF then
        "emoji"

    else
        "sign"


lexer : String -> Int -> List Token -> List Token
lexer src pos acc =
    case charAt pos src of
        Nothing ->
            List.reverse acc

        Just c ->
            let
                kind =
                    kindOf c

                end =
                    if kind == "string" then
                        stringEnd src (pos + 1)

                    else if kind == "sign" then
                        pos + size c

                    else
                        sameKind kind src (pos + size c)
            in
            lexer src end ({ kind = kind, from = pos, to = end } :: acc)


sameKind : String -> String -> Int -> Int
sameKind kind src pos =
    case charAt pos src of
        Just c ->
            if kindOf c == kind then
                sameKind kind src (pos + size c)

            else
                pos

        Nothing ->
            pos


stringEnd : String -> Int -> Int
stringEnd src pos =
    case charAt pos src of
        Just '"' ->
            pos + 1

        Just c ->
            stringEnd src (pos + size c)

        Nothing ->
            pos


show : String -> Token -> String
show src t =
    t.kind ++ " " ++ String.fromInt t.from ++ "-" ++ String.fromInt t.to ++ " " ++ String.slice t.from t.to src


line : Int -> String
line i =
    "wert" ++ String.fromInt i ++ " = \"😀 größe " ++ String.repeat (modBy 4 i) "𝄞" ++ "\" + 😣😀 中(" ++ String.fromInt (i * 7) ++ ") -- é🎼x\n"


check : String -> String -> List String
check name src =
    let
        tokens =
            lexer src 0 []
    in
    [ name ++ ": length " ++ String.fromInt (String.length src) ++ ", tokens " ++ String.fromInt (List.length tokens)
    , "  joined again: "
        ++ (if String.concat (List.map (\t -> String.slice t.from t.to src) tokens) == src then
                "yes"

            else
                "no"
           )
    , "  last: " ++ String.join " | " (List.map (show src) (List.reverse (List.take 6 (List.reverse tokens))))
    ]


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    short =
                        line 3

                    lines =
                        List.map (show short) (lexer short 0 []) ++ check "short" short ++ check "long" (String.concat (List.map line (List.range 1 300)))
                in
                ( List.foldl (\l _ -> always () (Debug.log "lexer" l)) () lines, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
