module Views exposing (main)

-- STR-3: suffix views. Long texts are cut, taken apart, joined, searched, compared and used as keys, in an order drawn from a seed; each
-- line must be what Elm 0.19.3 prints. Every text is made of blocks of five units, so no cut falls inside an emoji.

import Dict


blocks : List String
blocks =
    [ "ab cd", "é 中x€", "a😀é中", " 😀😀" ]


text : Int -> Int -> String
text kind n =
    String.repeat n (Maybe.withDefault "" (List.head (List.drop kind blocks)))


next : Int -> Int
next seed =
    modBy 2147483647 (seed * 48271)


hash : String -> Int
hash s =
    String.foldl (\c h -> modBy 1000000007 (h * 31 + Char.toCode c)) (String.length s) s


{-| one cut of s, again blocks of five units -}
cut : Int -> String -> String
cut seed s =
    let
        n =
            String.length s // 5

        k =
            5 * modBy (1 + n // 3) (seed // 8)
    in
    case modBy 8 seed of
        0 ->
            String.dropLeft k s

        1 ->
            String.right (5 * n - k) s

        2 ->
            String.slice k (5 * n) s

        3 ->
            String.slice k -5 s

        4 ->
            String.dropRight k s

        5 ->
            unconsUnits 5 s

        6 ->
            String.left 5 s ++ String.dropLeft (k + 5) s

        _ ->
            String.dropLeft (String.length s - 5 * n) s


{-| the rest after n units, one character at a time -}
unconsUnits : Int -> String -> String
unconsUnits n s =
    if n <= 0 then
        s

    else
        case String.uncons s of
            Just ( c, rest ) ->
                unconsUnits (n - String.length (String.fromChar c)) rest

            Nothing ->
                s


chain : Int -> Int -> String -> List String -> List String
chain steps seed s acc =
    if steps == 0 then
        acc

    else
        let
            t =
                cut seed s
        in
        chain (steps - 1) (next seed) (if String.length t < 30 then s else t) (t :: acc)


tokens : String -> Int -> Int -> Int
tokens s count sum =
    -- a tokenizer that looks at the first character and goes on with dropLeft
    case String.uncons s of
        Nothing ->
            count * 1000003 + sum

        Just ( ' ', _ ) ->
            tokens (String.trimLeft s) (count + 1) sum

        Just ( c, _ ) ->
            tokens (String.dropLeft (String.length (String.fromChar c)) s) count (modBy 1000003 (sum * 7 + Char.toCode c))


describe : String -> String
describe s =
    String.join " "
        [ String.fromInt (String.length s)
        , String.fromInt (hash s)
        , String.fromInt (List.length (String.indexes "é" s))
        , String.fromInt (hash (String.reverse s))
        , String.fromInt (hash (String.trimLeft s))
        , String.fromInt (List.length (String.words s))
        , String.fromInt (tokens s 0 0)
        ]


run : Int -> Int -> List String
run kind seed =
    let
        parts =
            chain 40 seed (text kind 400) []

        keyed =
            Dict.fromList (List.indexedMap (\i p -> ( p, i )) parts)

        found =
            List.filterMap (\p -> Dict.get (String.left 5 p ++ String.dropLeft 5 p) keyed) parts
    in
    List.map describe parts
        ++ [ "keys " ++ String.fromInt (Dict.size keyed) ++ " " ++ String.join "," (List.map String.fromInt found)
           , "sorted " ++ String.join "," (List.map (String.length >> String.fromInt) (List.sort (List.filter (\_ -> kind < 2) parts)))
           , "equal " ++ String.fromInt (List.length (List.filter identity (List.map2 (==) parts (List.drop 1 parts))))
           , "joined " ++ String.fromInt (hash (String.concat parts))
           ]


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                ( List.foldl (\l _ -> always () (Debug.log "views" l)) () (List.concatMap (\k -> List.concatMap (run k) [ 11, 12345, 777 + k ]) [ 0, 1, 2, 3 ])
                , Cmd.none
                )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
