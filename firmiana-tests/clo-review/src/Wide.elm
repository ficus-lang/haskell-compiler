module Wide exposing (main)

-- REV-1, attacks 1 and 2: results at and over the limit of 8 words, closures of more than 9 parameters, extensible records, a type with
-- the constructor names of another one, tasks and Cmd.map around closures that return tuples and Maybes.

import Other
import Process
import Task exposing (Task)


type Opt
    = Nothing
    | Just Int String


type W8
    = W8 Int Int Int Int Int Int Int
    | N8


type W9
    = W9 Int Int Int Int Int Int Int Int Int
    | N9


type Same a
    = Go Int a
    | No


type alias R9 =
    { a : Int, b : Float, c : String, d : Int, e : Bool, f : Char, g : List Int, h : Int, i : Int }


type alias R8 =
    { a : Int, b : Float, c : String, d : Int, e : Int, f : Int, g : List Int, h : Int }


log : String -> a -> a
log =
    Debug.log


pick : Int -> List a -> a -> a
pick n xs d =
    case xs of
        [] -> d
        x :: r -> if n <= 0 then x else pick (n - 1) r d


opts : List (Int -> Opt)
opts =
    [ \n -> Just n "o", \_ -> Nothing, \n -> if n > 1 then Nothing else Just -n "p" ]


maybes : List (Int -> Maybe.Maybe Int)
maybes =
    [ \n -> Maybe.Just n, \_ -> Maybe.Nothing, \n -> if n > 1 then Maybe.Nothing else Maybe.Just -n ]


useO : (Int -> Opt) -> Int -> String
useO f n =
    case f n of
        Just k s -> s ++ String.fromInt k
        Nothing -> "-"


useM : (Int -> Maybe.Maybe Int) -> Int -> String
useM f n =
    case f n of
        Maybe.Just k -> String.fromInt k
        Maybe.Nothing -> "-"


sames : List (Int -> Same String)
sames =
    [ \n -> Go n "s", \_ -> No ]


others : List (Int -> Other.Same String)
others =
    [ \n -> Other.Go n "t", \_ -> Other.No, \n -> Other.go n ]


useS : (Int -> Same String) -> (Int -> Other.Same String) -> Int -> String
useS f g n =
    case f n of
        Go a s ->
            case g a of
                Other.Go b t -> s ++ t ++ String.fromInt (a + b)
                Other.No -> s
        No -> Other.use g n


w8s : List (Int -> W8)
w8s =
    [ \n -> W8 n (n + 1) (n + 2) (n + 3) (n + 4) (n + 5) (n + 6), \_ -> N8 ]


w9s : List (Int -> W9)
w9s =
    [ \n -> W9 n (n + 1) (n + 2) (n + 3) (n + 4) (n + 5) (n + 6) (n + 7) (n + 8), \_ -> N9 ]


use89 : (Int -> W8) -> (Int -> W9) -> Int -> Int
use89 f g n =
    case f n of
        W8 a b c d e h i ->
            case g i of
                W9 j k l m o p q r s -> a + b * c - d + e * h + i + j - k + l * m + o - p + q * r + s
                N9 -> a - i
        N8 -> 0


r8 : Int -> String -> List (Int -> R8)
r8 k s =
    [ \n -> R8 n (toFloat n / 4) s k n k [ n, k ] (n * k), \n -> { a = 0, b = 0.5, c = "", d = n, e = n, f = n, g = [], h = k } ]


r9 : Int -> String -> List (Int -> R9)
r9 k s =
    [ \n -> R9 n (toFloat n / 4) s k (n > k) 'x' [ n, k ] (n * k) n, \n -> { a = 0, b = 0.5, c = "", d = n, e = True, f = 'é', g = [], h = k, i = 1 } ]


getA : (Int -> { r | a : Int, h : Int }) -> Int -> Int
getA f n =
    let
        r = f n
    in
    r.a * 100 + r.h


bump : (Int -> { r | a : Int }) -> Int -> { r | a : Int }
bump f n =
    let
        r = f n
    in
    { r | a = r.a + 1 }


ten : Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> ( Int, String )
ten a b c d e f g h i j =
    ( a + b * 2 + c * 3 + d * 4 + e * 5 + f * 6 + g * 7 + h * 8 + i * 9 + j * 10, String.fromInt j )


tens : Int -> List (Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> ( Int, String ))
tens k =
    [ ten, \a b c d e f g h i j -> ( k + a - j, "k" ), \a b c d e f g h i j -> ten k a a b c d e f (g + h) (i + j) ]


useTen : (Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> ( Int, String )) -> Int -> String
useTen f n =
    let
        ( a, s ) = f n 2 3 4 5 6 7 8 9 10
        nine = f 1 n 3 4 5 6 7 8 9
        ( b, t ) = nine 7
    in
    s ++ String.fromInt a ++ t ++ String.fromInt b


type Msg
    = Got (Result String ( Int, Maybe.Maybe Int ))
    | Wrap Int Msg
    | Tick (Maybe.Maybe ( Int, String ))


tasks : (Int -> Maybe.Maybe Int) -> (Int -> ( Int, String )) -> Int -> Task String ( Int, Maybe.Maybe Int )
tasks f g n =
    Process.sleep 1
        |> Task.map (\_ -> g n)
        |> Task.andThen
            (\( a, s ) ->
                case f a of
                    Maybe.Just b -> Task.succeed ( b + String.length s, f b )
                    Maybe.Nothing -> Task.fail s
            )


go : Int -> ()
go n =
    let
        _ = log "opts" ( List.map (\f -> useO f n) opts, List.map (\f -> useM f n) maybes, List.map (\f -> f n) opts )
        _ = log "same" (List.concatMap (\f -> List.map (\g -> useS f g n) others) sames)
        _ = log "w" (List.concatMap (\f -> List.map (\g -> use89 f g n) w9s) w8s)
        _ = log "r8" (List.map (\f -> ( getA f n, bump f n, f n )) (r8 (n + 1) "r"))
        _ = log "r9" (List.map (\f -> ( getA f n, bump f n, f n )) (r9 (n + 1) "r"))
        _ = log "ten" (List.map (\f -> useTen f n) (tens n))
    in
    ()


main : Program () Int Msg
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ = List.map go [ 0, 1, 2 ]
                    cmd i = Task.attempt Got (tasks (pick i maybes Maybe.Just) (\n -> ( n + i, String.repeat i "z" )) i)
                in
                ( 0, Task.perform Tick (Task.succeed (Maybe.Just ( 1, "t" ))) )
                    |> (\( m, c ) -> ( m, Cmd.batch [ c, Cmd.map (Wrap 1) (cmd 0) ] ))
        , update =
            \msg m ->
                let
                    _ = log "msg" ( m, msg )
                in
                case msg of
                    Wrap k (Got (Ok ( a, _ ))) -> if k > 3 then ( m, Cmd.none ) else ( m + a, Cmd.map (Wrap (k + 1)) (Task.attempt Got (tasks (pick k maybes Maybe.Just) (\n -> ( n + k, "q" )) k)) )
                    Wrap k _ -> if k > 3 then ( m, Cmd.none ) else ( m - 1, Cmd.map (Wrap (k + 1)) (Task.attempt Got (tasks (pick (k + 1) maybes Maybe.Just) (\n -> ( n, "e" )) 5)) )
                    _ -> ( m + 1, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
