module Slots exposing (main)

-- CLO-RET 2 (Ficus.Mono.UnboxClosure): closures that return a custom type, called where the result is matched at once or returned.
-- Function values chosen at run time, so that no call is a known one.

import Dict
import Platform


type Step
    = Done Int
    | More Int String
    | Pair ( Int, String ) Float
    | Stop


type alias Rec =
    { count : Int, name : String }


type Parser a
    = Parser (Int -> String -> Maybe ( Int, a ))


run : Parser a -> Int -> String -> Maybe ( Int, a )
run (Parser f) i s =
    f i s


digit : Parser Int
digit =
    Parser (\i s -> String.slice i (i + 1) s |> String.toInt |> Maybe.map (\d -> ( i + 1, d )))


char : String -> Parser String
char c =
    Parser
        (\i s ->
            if String.slice i (i + 1) s == c then
                Just ( i + 1, c )

            else
                Nothing
        )


map : (a -> b) -> Parser a -> Parser b
map g p =
    Parser
        (\i s ->
            case run p i s of
                Just ( j, x ) ->
                    Just ( j, g x )

                Nothing ->
                    Nothing
        )


andThen : (a -> Parser b) -> Parser a -> Parser b
andThen g p =
    Parser
        (\i s ->
            case run p i s of
                Just ( j, x ) ->
                    run (g x) j s

                Nothing ->
                    Nothing
        )


or : Parser a -> Parser a -> Parser a
or p q =
    Parser
        (\i s ->
            case run p i s of
                Nothing ->
                    run q i s

                found ->
                    found
        )


many : Parser a -> Parser (List a)
many p =
    Parser (\i s -> manyHelp p i s [])


manyHelp : Parser a -> Int -> String -> List a -> Maybe ( Int, List a )
manyHelp p i s acc =
    case run p i s of
        Just ( j, x ) ->
            manyHelp p j s (x :: acc)

        Nothing ->
            Just ( i, List.reverse acc )


number : Parser Int
number =
    digit |> andThen (\d -> many digit |> map (List.foldl (\x n -> n * 10 + x) d))


expr : () -> Parser Int
expr () =
    term
        |> andThen
            (\t ->
                or (char "+" |> andThen (\_ -> expr ()) |> map (\u -> t + u))
                    (Parser (\i _ -> Just ( i, t )))
            )


term : Parser Int
term =
    or number (char "(" |> andThen (\_ -> expr ()) |> andThen (\n -> char ")" |> map (\_ -> n)))


steps : List (Int -> String -> Step)
steps =
    [ \n _ -> Done n
    , \n s -> More (n * 2) (s ++ "!")
    , \n s -> Pair ( n, s ) (toFloat n / 4)
    , \_ _ -> Stop
    , \n s ->
        if n > 3 then
            More n s

        else
            Pair ( n - 1, String.reverse s ) 0.5
    ]


showStep : (Int -> String -> Step) -> Int -> String -> String
showStep f n s =
    case f n s of
        Done k ->
            "done " ++ String.fromInt k

        More k t ->
            "more " ++ String.fromInt k ++ t

        Pair ( a, b ) x ->
            "pair " ++ String.fromInt a ++ b ++ String.fromFloat x

        Stop ->
            "stop"


countDone : List (Int -> String -> Step) -> Int -> Int
countDone fs n =
    case fs of
        [] ->
            0

        f :: rest ->
            case f n "x" of
                Done k ->
                    k + countDone rest n

                More k _ ->
                    100 * k + countDone rest n

                _ ->
                    countDone rest (n + 1)


chain : List (Int -> Result String Int) -> Int -> Result String Int
chain fs n =
    case fs of
        [] ->
            Ok n

        [ f ] ->
            f n

        f :: rest ->
            case f n of
                Ok m ->
                    chain rest m

                Err e ->
                    Err (e ++ "/" ++ String.fromInt (List.length rest))


checks : List (Int -> Result String Int)
checks =
    [ \n ->
        if n < 100 then
            Ok (n + 1)

        else
            Err "big"
    , \n ->
        if modBy 7 n == 0 then
            Err ("seven " ++ String.fromInt n)

        else
            Ok (n * 3)
    , \n -> Ok (n - 1)
    ]


rename : String -> (Rec -> Maybe Rec) -> Rec -> String
rename label f r =
    case f r of
        Just new ->
            label ++ new.name ++ String.fromInt new.count

        Nothing ->
            label ++ "none"


grow : List Int -> Int -> Maybe (List Int)
grow xs n =
    if n > 2 then
        Just (n :: xs)

    else
        Nothing


useGrow : List (Int -> Maybe (List Int)) -> Int -> Int
useGrow fs n =
    case fs of
        f :: rest ->
            (case f n of
                Just ys ->
                    List.sum ys

                Nothing ->
                    -1
            )
                + useGrow rest (n + 1)

        [] ->
            0


nested : (Int -> Maybe (Maybe Int)) -> Int -> String
nested f n =
    case f n of
        Just (Just k) ->
            "jj" ++ String.fromInt k

        Just Nothing ->
            "jn"

        Nothing ->
            "n"


over : Int -> Int -> Int -> Maybe Int
over a b =
    if a > b then
        \c -> Just (a + c)

    else
        \_ -> Nothing


apply2 : (Int -> Int -> Int -> Maybe Int) -> Int -> Int
apply2 f n =
    case f n 3 1 of
        Just x ->
            x

        Nothing ->
            0


lines : List String
lines =
    [ String.join "," (List.map (\f -> showStep f 3 "ab") steps)
    , String.join "," (List.map (\f -> showStep f 7 "cd") (List.reverse steps))
    , String.fromInt (countDone steps 2)
    , Debug.toString (List.map (chain checks) [ 1, 5, 6, 99, 100, 200 ])
    , Debug.toString (List.map (\n -> List.map (\f -> f n) checks) [ 6, 7, 100 ])
    , String.join ","
        (List.map (\f -> rename "r:" f { count = 4, name = "n" })
            [ \r -> Just { r | count = r.count + 1 }, \_ -> Nothing, \r -> Just { r | name = r.name ++ r.name } ]
        )
    , String.fromInt (useGrow [ grow [ 1, 2 ], grow [], \_ -> Nothing, grow (List.range 1 10) ] 1)
    , String.join "," (List.map (\f -> nested f 5) [ \n -> Just (Just n), \_ -> Just Nothing, \_ -> Nothing ])
    , Debug.toString (List.map (apply2 over) [ 1, 4, 9 ])
    , Debug.toString (List.map (\s -> run (expr ()) 0 s) [ "12+(3+4)+5", "7", "(1+2", "+", "(((8)))+1" ])
    , Debug.toString (List.filterMap (\s -> run (many (or number (map String.length (char "a")))) 0 s) [ "1a2", "aa", "" ])
    , Debug.toString (Dict.map (\_ f -> f 2 "z") (Dict.fromList (List.indexedMap Tuple.pair steps)))
    ]


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        List.map (Debug.log "line") lines
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
