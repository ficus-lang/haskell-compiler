module Slots exposing (main)

-- CLO-RET 2 (Firmiana.Mono.UnboxClosure): closures that return a custom type, called where the result is matched at once or returned.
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


-- CLO-RET 3 (version C, Firmiana.Mono.UnboxVersionC): functions that call each other, a result that is a value of a list, a result given on
-- whole, and a generic function (its type argument is a reference there) in the last call of one that builds the pair


type Mark
    = Dot Int
    | Named String Int
    | Blank


evens : Int -> String -> Mark
evens n s =
    if n <= 0 then
        Named s n

    else if n > 50 then
        Blank

    else
        odds (n - 1) (s ++ "e")


odds : Int -> String -> Mark
odds n s =
    if n == 3 then
        Dot (String.length s)

    else
        evens (n - 1) (s ++ "o")


choose : List Mark -> Int -> Mark
choose marks n =
    case marks of
        [] ->
            if n > 1 then
                Dot n

            else
                Named "none" n

        mark :: rest ->
            if n <= 0 then
                mark

            else
                choose rest (n - 1)


markText : Int -> String
markText n =
    let
        kept =
            [ Dot 1, Named "kept" 2, Blank ]

        one =
            case evens n "" of
                Dot k ->
                    "dot" ++ String.fromInt k

                Named s k ->
                    s ++ String.fromInt k

                Blank ->
                    "blank"

        two =
            case odds n "." of
                Named s _ ->
                    s

                _ ->
                    "other"

        three =
            case choose kept n of
                Dot k ->
                    k

                Named s k ->
                    String.length s + k

                Blank ->
                    -1
    in
    one ++ "/" ++ two ++ "/" ++ String.fromInt three


firstOf : (Int -> Maybe a) -> (Int -> Maybe a) -> Int -> Maybe a
firstOf f g n =
    case f n of
        Nothing ->
            g (n + 1)

        found ->
            found


lookup : List (Int -> Maybe ( Int, String )) -> Int -> Maybe ( Int, String )
lookup fs n =
    case fs of
        f :: g :: _ ->
            if n == 3 then
                Just ( n, "three" )

            else
                firstOf f g n

        _ ->
            Nothing


lookupText : List (Int -> Maybe ( Int, String )) -> Int -> String
lookupText fs n =
    case lookup fs n of
        Just ( k, s ) ->
            s ++ String.fromInt k

        Nothing ->
            "-"


tables : String -> List (Int -> Maybe ( Int, String ))
tables s =
    [ \n ->
        if n > 4 then
            Just ( n * 2, s ++ "a" )

        else
            Nothing
    , \n ->
        if n > 2 then
            Just ( n, s )

        else
            Nothing
    ]


-- the constructors without the type's argument are given on where the argument changes: `Reply a` is matched, `Reply (List a)` returned


type Reply a
    = Reply Int a
    | Short
    | Wrong String


fromTable : List (Reply a) -> Int -> Reply a
fromTable table =
    \i ->
        case List.drop i table of
            reply :: _ ->
                reply

            [] ->
                Short


repeat : Int -> (Int -> Reply a) -> Int -> List a -> Reply (List a)
repeat n step i done =
    if n <= 0 then
        Reply i done

    else
        case step i of
            Reply next a ->
                repeat (n - 1) step next (a :: done)

            Short ->
                Short

            Wrong message ->
                Wrong message


replyText : (Int -> Reply (List Char)) -> Int -> String
replyText f i =
    case f i of
        Reply next cs ->
            String.fromList cs ++ String.fromInt next

        Short ->
            "short"

        Wrong message ->
            message


readers : List (Int -> Reply Char)
readers =
    [ fromTable [ Reply 1 'a', Reply 2 'b', Reply 3 'c' ]
    , fromTable [ Reply 2 'd', Short, Reply 1 'e' ]
    , fromTable [ Reply 1 'f', Wrong ("no " ++ String.fromInt (List.length steps0)) ]
    ]


steps0 : List Int
steps0 =
    List.range 1 4


replies : List String
replies =
    List.map (\f -> replyText f 0) (List.concatMap (\step -> [ \i -> repeat 1 step i [], \i -> repeat 2 step i [], \i -> repeat 4 step i [] ]) readers)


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
    , String.join "," (List.map markText [ 0, 1, 2, 3, 4, 5, 51 ])
    , String.join "," (List.map (lookupText (tables "t")) [ 0, 1, 2, 3, 4, 5 ])
    , String.join "," replies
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
