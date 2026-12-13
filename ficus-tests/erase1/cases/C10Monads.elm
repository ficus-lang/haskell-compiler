module Main exposing (main)

-- The types that gain most: functions in a constructor. A parser, a state monad, a continuation, a writer, a lazy stream; loops in
-- them; recursive ones through a function that delays.
-- MUTATE
-- ERASED Parser State Cont Writer Stream Reader


type Parser a
    = Parser (String -> Result String ( a, String ))


type State s a
    = State (s -> ( a, s ))


type Cont r a
    = Cont ((a -> r) -> r)


type Writer a
    = Writer ( a, List String )


type Reader e a
    = Reader (e -> a)


type Stream a
    = Stream (() -> ( a, Stream a ))


run : Parser a -> String -> Result String ( a, String )
run (Parser p) s =
    p s


succeed : a -> Parser a
succeed a =
    Parser (\s -> Ok ( a, s ))


andThen : (a -> Parser b) -> Parser a -> Parser b
andThen f (Parser p) =
    Parser
        (\s ->
            case p s of
                Err e ->
                    Err e

                Ok ( a, rest ) ->
                    run (f a) rest
        )


map2 : (a -> b -> c) -> Parser a -> Parser b -> Parser c
map2 f pa pb =
    andThen (\a -> andThen (\b -> succeed (f a b)) pb) pa


or : Parser a -> Parser a -> Parser a
or (Parser p) (Parser q) =
    Parser
        (\s ->
            case p s of
                Err _ ->
                    q s

                ok ->
                    ok
        )


lazy : (() -> Parser a) -> Parser a
lazy thunk =
    Parser (\s -> run (thunk ()) s)


char : (Char -> Bool) -> Parser Char
char ok =
    Parser
        (\s ->
            case String.uncons s of
                Just ( c, rest ) ->
                    if ok c then
                        Ok ( c, rest )

                    else
                        Err ("unexpected " ++ String.fromChar c)

                Nothing ->
                    Err "end"
        )


many : Parser a -> Parser (List a)
many p =
    or (map2 (::) p (lazy (\_ -> many p))) (succeed [])


number : Parser Int
number =
    map2 (\d ds -> Maybe.withDefault 0 (String.toInt (String.fromList (d :: ds)))) (char Char.isDigit) (many (char Char.isDigit))


sum : Parser Int
sum =
    map2 (\a b -> a + List.sum b) atom (many (map2 (\_ n -> n) (char ((==) '+')) atom))


atom : Parser Int
atom =
    or number (map2 (\_ n -> n) (char ((==) '(')) (map2 (\n _ -> n) (lazy (\_ -> sum)) (char ((==) ')'))))


next : State Int Int
next =
    State (\s -> ( s, s + 1 ))


bind : (a -> State s b) -> State s a -> State s b
bind f (State g) =
    State
        (\s ->
            let
                ( a, s1 ) =
                    g s

                (State h) =
                    f a
            in
            h s1
        )


label : List a -> State Int (List ( Int, a ))
label xs =
    case xs of
        [] ->
            State (\s -> ( [], s ))

        x :: rest ->
            next |> bind (\n -> label rest |> bind (\ls -> State (\s -> ( ( n, x ) :: ls, s ))))


evalState : s -> State s a -> a
evalState s (State f) =
    Tuple.first (f s)


callcc : Int -> Cont String Int
callcc n =
    Cont
        (\k ->
            if n > 3 then
                "early"

            else
                k (n * 2)
        )


runCont : Cont r a -> (a -> r) -> r
runCont (Cont c) k =
    c k


tell : String -> Writer a -> Writer a
tell w (Writer ( a, ws )) =
    Writer ( a, w :: ws )


ask : (e -> a) -> Reader e a
ask =
    Reader


local : (e -> e) -> Reader e a -> Reader e a
local f (Reader g) =
    Reader (f >> g)


nats : Int -> Stream Int
nats n =
    Stream (\_ -> ( n, nats (n + 1) ))


smap : (a -> b) -> Stream a -> Stream b
smap f (Stream s) =
    Stream (\_ -> Tuple.mapBoth f (smap f) (s ()))


take : Int -> Stream a -> List a -> List a
take n (Stream s) acc =
    if n <= 0 then
        List.reverse acc

    else
        let
            ( x, rest ) =
                s ()
        in
        take (n - 1) rest (x :: acc)


out : List String
out =
    [ Debug.toString (run sum "1+(2+30)+4x")
    , Debug.toString (run sum "1+(2+30")
    , Debug.toString (run sum "")
    , Debug.toString (Result.map (Tuple.mapSecond String.length) (run (many (char Char.isAlpha)) (String.repeat 300 "ab" ++ "1")))
    , Debug.toString (evalState 10 (label [ "a", "b", "c" ]))
    , runCont (callcc 2) String.fromInt
    , runCont (callcc 5) String.fromInt
    , Debug.toString (tell "x" (tell "y" (Writer ( 1, [] ))))
    , Debug.toString ((\(Reader r) -> r { n = 4 }) (local (\e -> { e | n = e.n + 1 }) (ask .n)))
    , Debug.toString (take 5 (smap (\x -> x * x) (nats 3)) [])
    , Debug.toString (List.sum (take 2000 (nats 1) []))
    ]


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        List.map (Debug.log "out") out
                in
                ( (), Cmd.none )
        , update = \_ model -> ( model, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
