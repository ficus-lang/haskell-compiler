module Halves exposing (main)

{-| STR-2: the differences that remain when a position cuts a character above U+FFFF (C and WASM give U+FFFD for each half, Elm keeps
the surrogate). The lines `same` are equal in Elm and Firmiana, the lines `differs` are not: strunits.py has both texts.
-}


emoji : String
emoji =
    "😀"


yes : Bool -> String
yes b =
    if b then
        "yes"

    else
        "no"


ints : List Int -> String
ints l =
    String.join "," (List.map String.fromInt l)


codes : String -> String
codes s =
    case String.uncons s of
        Just ( c, rest ) ->
            String.fromInt (Char.toCode c) ++ " then " ++ String.fromInt (String.length rest)

        Nothing ->
            "nothing"


lines : List ( String, String )
lines =
    [ ( "same", "lengths of the halves " ++ ints [ String.length (String.left 1 emoji), String.length (String.dropLeft 1 emoji), String.length (String.right 1 emoji), String.length (String.dropRight 1 emoji) ] )
    , ( "same", "cut texts " ++ String.join "|" [ String.left 2 "a😀b", String.dropLeft 2 "a😀b", String.slice 2 5 "a😀😣b", String.slice 2 3 "a😀b", String.dropRight 2 "a😀b" ] )
    , ( "same", "pad " ++ String.join "|" [ String.padLeft 4 '.' emoji, String.padRight 3 '.' emoji, String.pad 5 '.' emoji, String.padLeft 5 '😣' "ab" ] )
    , ( "same", "uncons of the whole " ++ codes "😀b" )
    , ( "same", "a half and more text " ++ ints [ String.length (String.left 1 emoji ++ "é😣"), String.length (String.reverse "a😀b") ] )
    , ( "differs", "the two halves joined give the character: " ++ yes (String.left 1 emoji ++ String.dropLeft 1 emoji == emoji) )
    , ( "differs", "joined " ++ (String.left 2 "a😀b" ++ String.dropLeft 2 "a😀b") )
    , ( "differs", "the two halves are equal: " ++ yes (String.left 1 emoji == String.dropLeft 1 emoji) )
    , ( "differs", "uncons of the second half " ++ codes (String.dropLeft 1 "😀b") )
    , ( "differs", "split \"\" " ++ ints (List.map String.length (String.split "" "a😀b")) )
    , ( "differs", "a half is found in the character: " ++ yes (String.contains (String.left 1 emoji) "a😀") ++ " [" ++ ints (String.indexes (String.dropLeft 1 emoji) "a😀") ++ "]" )
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\( k, l ) _ -> always () (Debug.log k l)) () lines, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
