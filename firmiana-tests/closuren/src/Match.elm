module Match exposing (main)

-- CLO-RET 4 (Firmiana.Mono.InlineMatch): functions that take one argument apart, given a call. Debug.log shows the order of evaluation and
-- that every argument is evaluated once; the type variables hold structs, numbers and references.

import Platform


type alias P =
    { at : Int, name : String }


type Shape
    = Dot
    | Line Int ( Int, Int )
    | Named P


half : Int -> Maybe Int
half n =
    if modBy 2 (Debug.log "half" n) == 0 then
        Just (n // 2)

    else
        Nothing


pair : Int -> String -> Maybe ( Int, String )
pair n s =
    if n > 0 then
        Just ( n, s ++ String.fromInt n )

    else
        Nothing


person : Int -> Maybe P
person n =
    if n > 1 then
        Just { at = n, name = "p" ++ String.fromInt n }

    else
        Nothing


check : Int -> Result String ( Int, Int )
check n =
    if n > 2 then
        Ok ( n, n * n )

    else
        Err ("small " ++ String.fromInt (Debug.log "check" n))


shape : Int -> Shape
shape n =
    case modBy 3 n of
        0 ->
            Dot

        1 ->
            Line n ( n + 1, n + 2 )

        _ ->
            Named { at = n, name = "n" }



-- helpers of the shape, with the matched argument first, in the middle and last


orElse : a -> Maybe a -> a
orElse d m =
    case m of
        Just x ->
            x

        Nothing ->
            d


fold : (a -> b) -> Maybe a -> (() -> b) -> b
fold f m g =
    case m of
        Just x ->
            f x

        Nothing ->
            g ()


when : Maybe a -> b -> b -> ( b, Int )
when m yes no =
    case m of
        Just _ ->
            ( yes, 1 )

        Nothing ->
            ( no, 0 )


both : (a -> a -> b) -> Maybe a -> Maybe b
both f m =
    case m of
        Just x ->
            Just (f x x)

        Nothing ->
            Nothing


twice : (a -> Int) -> Maybe a -> ( Int, List (a -> Int) )
twice f m =
    case m of
        Just x ->
            ( f x + f x, [ f, f ] )

        Nothing ->
            ( 0, [ f ] )


size : Int -> Shape -> Int
size k s =
    case s of
        Dot ->
            k

        Line a ( b, c ) ->
            k * a + b * c

        Named p ->
            p.at + String.length p.name + k


swap : Result e a -> Result a e
swap r =
    case r of
        Ok a ->
            Err a

        Err e ->
            Ok e


toList : Maybe a -> List a
toList m =
    case m of
        Just x ->
            [ x ]

        Nothing ->
            []


firstOf : List (Int -> Maybe a) -> a -> Int -> a
firstOf fs d n =
    case fs of
        [] ->
            d

        f :: rest ->
            orElse (firstOf rest d n) (f n)


pick : (Int -> Maybe a) -> a -> Int -> a
pick f d n =
    if n > 90 then
        pick f d (n - 1)

    else
        orElse d (f n)


ignored : a -> Maybe b -> Bool
ignored _ m =
    case m of
        Just _ ->
            True

        Nothing ->
            False


log : String -> a -> a
log s x =
    Debug.log s x


show : ( Int, String ) -> String
show ( n, s ) =
    s ++ "/" ++ String.fromInt n


showP : P -> String
showP p =
    p.name ++ "@" ++ String.fromInt p.at



-- a chain through function values: the parser shape


type alias Step a =
    Int -> Maybe ( Int, a )


next : Step a -> (a -> Step b) -> Step b
next p f =
    \i -> Maybe.andThen (\( j, x ) -> f x j) (p i)


also : Step a -> Step b -> Step ( a, b )
also p q =
    \i ->
        p i
            |> Maybe.andThen (\( j, x ) -> Maybe.map (\( k, y ) -> ( k + i, ( x, y ) )) (q j))


named : Int -> String -> Step String
named n s =
    \i ->
        let
            x =
                i + n
        in
        Maybe.map (\( j, t ) -> ( j + x, List.foldl (\c acc -> acc ++ c ++ String.fromInt x) t [ "a", s ] )) (pair x s)


steps : List (Step String)
steps =
    [ named 1 "u"
    , next (named 2 "v") (\t -> named (String.length t) t)
    , \i -> Maybe.map (\( j, ( a, b ) ) -> ( j, a ++ "+" ++ b )) (also (named 3 "w") (named 0 "z") i)
    , \_ -> Nothing
    ]


count : Int -> Int -> Int
count acc n =
    if n <= 0 then
        acc

    else
        count (orElse acc (Maybe.map (\x -> x + acc) (half n))) (n - 1)


lines : Int -> List String
lines n =
    let
        x =
            n + 1

        j =
            String.fromInt n
    in
    [ show (Maybe.withDefault (log "default" ( n, "d" )) (pair (log "pair" n) j))
    , show (orElse ( 0, "none" ) (pair (n - 1) j))
    , showP (Maybe.withDefault { at = 0, name = "nobody" } (person n))
    , fold showP (person n) (\() -> "no person " ++ j)
    , Debug.toString (when (half n) (log "yes" x) (log "no" n))
    , Debug.toString (when (person n) x n)
    , Debug.toString (both (\a b -> a.at * b.at + x) (person n))
    , Debug.toString (Tuple.first (twice (\p -> p.at + x) (person n)))
    , String.fromInt (List.length (Tuple.second (twice (\( a, s ) -> a + x + String.length s) (pair n j))))
    , String.fromInt (List.sum (List.map (\f -> f ( n, j )) (Tuple.second (twice (\( a, s ) -> a * x + String.length s) (pair n j)))))
    , String.fromInt (size (log "k" x) (shape (log "s" n)))
    , Debug.toString (swap (check n))
    , Debug.toString (Result.map (\( a, b ) -> { sum = a + b, x = x }) (check n))
    , Debug.toString (Result.andThen (\( a, b ) -> if a > 3 then Ok (b - a) else Err "three") (check n))
    , Debug.toString (Result.withDefault ( 0, 0 ) (check n))
    , Debug.toString (Result.mapError String.length (check n))
    , Debug.toString (Result.toMaybe (check n))
    , Debug.toString (Maybe.map2 (\a ( b, s ) -> ( a + b, s )) (half n) (pair n j))
    , Debug.toString (ignored (log "ignored" n) (person n))
    , Debug.toString (Maybe.map (Tuple.mapFirst ((+) x)) (pair n j))
    , Debug.toString (Maybe.andThen half (half n))
    , Debug.toString (Maybe.map (always ( j, x )) (person n))
    , Debug.toString (Maybe.map .name (person n))
    , Debug.toString (person n |> Maybe.andThen (\p -> pair (p.at - 2) p.name) |> Maybe.map (\( a, s ) -> { a = a, s = s, x = x }) |> Maybe.withDefault { a = x, s = j, x = n })
    , Debug.toString (toList (person n) ++ toList (person (n - 1)))
    , Debug.toString (toList (pair n j))
    , Debug.toString (Maybe.map List.singleton (pair n j))
    , Debug.toString (firstOf [ person, \k -> person (k + 1) ] { at = 0, name = j } n)
    , Debug.toString (pick (\k -> pair k j) ( x, "none" ) (n + 90))
    , String.fromInt (count 0 n)
    ]
        ++ List.map (\s -> Debug.toString (Maybe.map (\( k, t ) -> ( t, k + x )) (s n))) steps


main : Program () () ()
main =
    let
        _ =
            List.map (Debug.log "line") (List.concatMap lines [ 0, 1, 2, 3, 4, 7 ])
    in
    Platform.worker { init = \_ -> ( (), Cmd.none ), update = \_ m -> ( m, Cmd.none ), subscriptions = \_ -> Sub.none }
