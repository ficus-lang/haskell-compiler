module Loops exposing (Flags, run)

import Dict exposing (Dict)


type alias R =
    { n : Int, s : String }


type alias Flags =
    { shape : String, n : Int }


append : Int -> String -> String
append n s =
    if n <= 0 then
        s

    else
        append (n - 1) (s ++ "abcdefgh")


prepend : Int -> String -> String
prepend n s =
    if n <= 0 then
        s

    else
        prepend (n - 1) ("abcdefgh" ++ s)


both : Int -> String -> String
both n s =
    if n <= 0 then
        s

    else
        both (n - 1) ("(abc" ++ s ++ "def)")


foldApp : Int -> String -> String
foldApp n s =
    List.foldl (\i acc -> acc ++ String.fromInt i ++ ",") s (List.range 1 n)


concatF : Int -> String -> String
concatF n s =
    List.foldl (\i acc -> String.concat [ acc, String.fromInt i, "," ]) s (List.range 1 n)


joinF : Int -> String -> String
joinF n s =
    List.foldl (\i acc -> String.join "," [ acc, String.fromInt i ]) s (List.range 1 n)


rec : Int -> R -> R
rec n r =
    if n <= 0 then
        r

    else
        rec (n - 1) { r | s = r.s ++ "abcdefgh", n = r.n + 1 }


dict : Int -> Dict Int String -> Dict Int String
dict n d =
    if n <= 0 then
        d

    else
        dict (n - 1) (Dict.update (modBy 2 n) (Maybe.map (\s -> s ++ "abcdefgh")) d)


owners : Int -> String -> String -> Int -> Int
owners n old s acc =
    if n <= 0 then
        acc + String.length old + String.length s

    else
        owners (n - 1) s (s ++ "abcdefgh") (acc + String.length old)


readEnd : Int -> String -> String
readEnd n s =
    if n <= 0 then
        s

    else if String.endsWith "h" s then
        readEnd (n - 1) (s ++ "abcdefgh")

    else
        readEnd (n - 1) (s ++ "h")


index : Int -> String -> String
index n s =
    if n <= 0 then
        s

    else if String.right 1 s == "é" then
        index (n - 1) (s ++ "abcdefé")

    else
        index (n - 1) (s ++ "é")


cons : Int -> String -> String
cons n s =
    if n <= 0 then
        s

    else
        cons (n - 1) (String.cons 'a' s)


hash : String -> Int
hash s =
    String.foldl (\c h -> modBy 1000003 (h * 31 + Char.toCode c)) 7 s + String.length s


run : Flags -> Int
run f =
    case f.shape of
        "append" ->
            hash (append f.n "")

        "prepend" ->
            hash (prepend f.n "")

        "both" ->
            hash (both f.n "")

        "foldApp" ->
            hash (foldApp f.n "")

        "concatF" ->
            hash (concatF f.n "")

        "joinF" ->
            hash (joinF f.n "")

        "rec" ->
            hash (rec f.n { n = 0, s = "" }).s

        "dict" ->
            Dict.foldl (\_ s h -> h + hash s) 0 (dict f.n (Dict.fromList [ ( 0, "" ), ( 1, "" ) ]))

        "owners" ->
            owners f.n "" "" 0

        "readEnd" ->
            hash (readEnd f.n "")

        "index" ->
            hash (index f.n "")

        "cons" ->
            hash (cons f.n "")

        _ ->
            -1
