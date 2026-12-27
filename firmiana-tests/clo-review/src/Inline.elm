module Inline exposing (main)

-- REV-1, attack 3: InlineMatch: order of evaluation seen with Debug.log, arguments that are not used, names bound twice, a function
-- that is used in several branches, structs behind type variables.


log : String -> a -> a
log =
    Debug.log


type Opt a b
    = No
    | A a
    | B b
    | AB a b


parse : Int -> Maybe Int
parse n =
    if log "parse" n > 2 then Just (n * 2) else Nothing


pairs : Int -> Maybe ( Int, String )
pairs n =
    if log "pairs" n > 1 then Just ( n, String.fromInt n ) else Nothing


opt : Int -> Opt Int ( Int, String )
opt n =
    case modBy 4 (log "opt" n) of
        0 -> No
        1 -> A n
        2 -> B ( n, "b" )
        _ -> AB n ( n, "ab" )


first : Maybe Int -> Int -> Int -> Int
first m a b =
    case m of
        Just x -> x + a
        Nothing -> b


middle : Int -> Maybe Int -> Int -> Int
middle a m b =
    case m of
        Just x -> x * 10 + a
        Nothing -> a - b


final : Int -> Int -> Maybe Int -> Int
final a b m =
    case m of
        Just a1 -> a1 + a
        Nothing -> a


unused : Int -> Maybe Int -> Int
unused _ m =
    case m of
        Just x -> x
        Nothing -> 0


both : (a -> r) -> (b -> r) -> (a -> b -> r) -> r -> Opt a b -> r
both f g h d o =
    case o of
        No -> d
        A x -> f x
        B y -> g y
        AB x y -> h x y


twice : (Int -> Int) -> Maybe Int -> Int
twice f m =
    case m of
        Just x -> f (f x) + f x
        Nothing -> f 0


andThen : (a -> Maybe b) -> Maybe a -> Maybe b
andThen f m =
    case m of
        Just x -> f x
        Nothing -> Nothing


withDefault : a -> Maybe a -> a
withDefault d m =
    case m of
        Just x -> x
        Nothing -> d


bi : Maybe a -> Maybe b -> Maybe ( a, b )
bi ma mb =
    case ma of
        Just a ->
            case mb of
                Just b -> Just ( a, b )
                Nothing -> Nothing
        Nothing -> Nothing


swapA : Int -> Int -> Maybe Int -> ( Int, Int )
swapA x y m =
    case m of
        Just z -> ( y, x + z )
        Nothing -> ( x, y )


names : Int -> Int -> Int -> List ( Int, Int )
names x y z =
    [ swapA y x (parse z), swapA z y (parse x), swapA (x + 1) (y + 1) (parse (z + 1)) ]


crash : Int -> Int
crash n =
    if n > 1000 then Debug.todo "never" else log "crash" n


go : Int -> ()
go n =
    let
        _ = log "first" (first (parse n) (log "a" n) (log "b" (n + 1)))
        _ = log "middle" (middle (log "a" n) (parse n) (log "b" (n + 1)))
        _ = log "middle2" (middle (log "a" n) (parse n) 7)
        _ = log "final" (final (log "a" n) (log "b" 2) (parse n))
        _ = log "pipe" (parse n |> final (log "a" n) (crash n))
        _ = log "unused" (unused (log "u" n) (parse n))
        _ = log "unused2" (parse n |> unused (crash n))
        _ = log "both" (List.map (\i -> opt i |> both (\x -> log "f" x + 1) (\( x, s ) -> log s x + 2) (\x ( y, s ) -> log s (x * y)) (log "d" 0)) [ n, n + 1, n + 2, n + 3 ])
        _ = log "both2" (opt n |> both identity Tuple.first (\a ( b, _ ) -> a + b) (log "e" 9))
        _ = log "twice" (parse n |> twice (\x -> log "t" (x + n)))
        _ = log "chain" (parse n |> andThen parse |> andThen (\x -> parse (x - 9) |> andThen (\y -> if y == x then Nothing else pairs (x + y))) |> withDefault ( log "def" 1, "dflt" ))
        _ = log "map" (pairs n |> Maybe.map (\( a, s ) -> ( s, a )) |> Maybe.withDefault ( "none", log "wd" n ))
        _ = log "bi" ( bi (parse n) (pairs n), bi (pairs n) (parse (n - 1)), bi (pairs (n + 2)) (pairs n) |> Maybe.map (\( ( a, _ ), ( _, t ) ) -> t ++ String.fromInt a) )
        _ = log "names" (names n (n + 1) (n + 2))
        _ = log "nested" (first (Maybe.map (\x -> x + 1) (parse (first (parse n) 1 (log "in" 3)))) n (n + 1))
        k = log "k" (n * 3)
        f x = if x > k then Just ( x, k ) else Nothing
        _ = log "local" (f (log "arg" (n * 4)) |> andThen (\( x, y ) -> f (x + y)) |> Maybe.map (\( x, y ) -> [ x, y, k ]))
        _ = log "map2" (Maybe.map2 (\a b -> ( a, b )) (parse n) (pairs n))
        _ = log "res" (String.toInt (log "s" "12") |> Result.fromMaybe (log "err" "bad") |> Result.map ((+) (log "p" 1)) |> Result.mapError String.length |> Result.andThen (\x -> if x > n then Ok (log "ok" x) else Err (log "er" 3)))
    in
    ()


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> let _ = List.map go [ 1, 2, 3, 4 ] in ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
