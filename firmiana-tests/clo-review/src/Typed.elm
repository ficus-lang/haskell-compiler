module Typed exposing (main)

-- REV-1, attack 1: one closure entered through the typed and the general entry; partial and over-application; closures in records, lists,
-- dictionaries, JSON decoders; closures that return closures. The reference is Elm's output.

import Array
import Dict exposing (Dict)
import Json.Decode as D


type Res a
    = None
    | One a
    | Two Int a
    | Flt Float Bool


type alias R =
    { q : Int, s : String }


type alias Fs =
    { f : Int -> Maybe Int, g : Int -> ( Int, String ), h : Int -> R, k : Int -> Res String }


log : String -> a -> a
log =
    Debug.log


apply : (a -> b) -> a -> b
apply f x =
    f x


apply2 : (a -> b -> c) -> a -> b -> c
apply2 f x y =
    f x y


pick : Int -> List a -> a -> a
pick n xs d =
    case xs of
        [] ->
            d

        x :: r ->
            if n <= 0 then
                x

            else
                pick (n - 1) r d


maybes : Int -> String -> List (Int -> Maybe Int)
maybes n s =
    [ \x -> if x > n then Just (x - n) else Nothing
    , \x -> String.toInt (s ++ String.fromInt x)
    , \_ -> Nothing
    , Just
    , always (Just n)
    , \x -> List.head (List.drop x [ n, n + 1, n + 2 ])
    , add3 n 1 >> Just
    ]


add3 : Int -> Int -> Int -> Int
add3 a b c =
    a * 100 + b * 10 + c


useM : (Int -> Maybe Int) -> Int -> Int
useM f x =
    case f x of
        Just y ->
            y * 2

        Nothing ->
            -1


useT : (Int -> ( Int, String )) -> Int -> String
useT f x =
    let
        ( a, b ) =
            f x
    in
    b ++ String.fromInt a


useR : (Int -> R) -> Int -> String
useR f x =
    let
        r =
            f x
    in
    r.s ++ String.fromInt r.q


useRes : (Int -> Res String) -> Int -> String
useRes f x =
    case f x of
        None ->
            "none"

        One s ->
            "one " ++ s

        Two n s ->
            "two " ++ String.fromInt n ++ s

        Flt a b ->
            "flt " ++ String.fromFloat a ++ (if b then "T" else "F")


curried : Int -> String -> (Int -> Maybe Int)
curried n s =
    if n == 0 then
        String.toInt << (++) s << String.fromInt

    else if n == 1 then
        \x -> Just (x + String.length s)

    else
        let
            m =
                n * 2
        in
        \x -> if x == m then Nothing else Just m


flat : Int -> String -> Int -> Maybe Int
flat n s x =
    if x < 0 then
        Nothing

    else
        Just (n + x + String.length s)


use3 : (Int -> String -> Int -> Maybe Int) -> Int -> String -> Int -> Int
use3 f a b c =
    case f a b c of
        Just y ->
            y

        Nothing ->
            -7


use2 : (Int -> String -> (Int -> Maybe Int)) -> Int -> String -> List Int -> List Int
use2 f a b cs =
    let
        g =
            f a b
    in
    List.map
        (\c ->
            case g c of
                Just y ->
                    y

                Nothing ->
                    -8
        )
        cs


tuples : Int -> String -> List (Int -> ( Int, String ))
tuples n s =
    [ \x -> ( x + n, s )
    , \x -> ( x, String.fromInt n )
    , Tuple.pair n >> Tuple.mapSecond String.fromInt
    , \x -> if x > 2 then ( n, s ++ s ) else ( 0, "" )
    ]


recs : Int -> String -> List (Int -> R)
recs n s =
    [ \x -> R n (s ++ String.fromInt x)
    , \x -> { q = x * n, s = s }
    , \x -> { s = String.repeat x s, q = n }
    ]


ress : Int -> String -> List (Int -> Res String)
ress n s =
    [ \x -> if x > 1 then One s else None
    , \x -> Two x (s ++ "!")
    , \x -> Flt (toFloat x / toFloat n) (x > 1)
    , Two n << String.fromInt
    , always None
    , \x ->
        case x of
            0 -> None
            1 -> One "a"
            2 -> Two 2 s
            _ -> Flt 0.1 False
    ]


both : (Int -> Maybe Int) -> Int -> ( Int, List (Maybe Int), Maybe Int )
both f x =
    ( useM f x, List.map f [ x, x + 1 ], apply f x )


chain : Int -> Int -> (Int -> (Int -> ( Int, String )))
chain a b =
    \c ->
        let
            z = a + b * c
        in
        \d -> ( z + d, String.fromInt c )


table : Dict String (Int -> Maybe Int)
table =
    Dict.fromList [ ( "a", \x -> Just (x + 1) ), ( "b", \_ -> Nothing ), ( "c", String.fromInt >> String.toInt ) ]


dec : (Int -> Maybe Int) -> (Int -> ( Int, String )) -> D.Decoder ( Int, ( Int, String ) )
dec f g =
    D.field "x" D.int
        |> D.andThen
            (\x ->
                case f x of
                    Just y -> D.succeed ( y, g x )
                    Nothing -> D.fail "no"
            )


go : Int -> String -> Int -> ()
go n s u =
    let
        ms = maybes n s
        _ = log "both" (List.map (\f -> both f u) ms)
        _ = log "general" (List.map (\f -> apply2 apply f u) ms)
        _ = log "picked" (List.map (\i -> useM (pick i ms Just) (u + i)) (List.range 0 7))
        _ = log "tuples" (List.map (\f -> ( useT f u, f 3, apply f 1 )) (tuples n s))
        _ = log "recs" (List.map (\f -> ( useR f u, f 2, apply f 1 )) (recs n s))
        _ = log "ress" (List.map (\f -> ( List.map (useRes f) [ 0, 1, 2, 3 ], f 3, apply f 1 )) (ress n s))
        _ = log "curried" (List.map (\f -> ( use3 f u s 5, use2 f u s [ 1, 2, 3, 4 ], List.map (f u s) [ 4, -4 ] )) [ curried, flat, \a b c -> Just (a + c), \a _ -> if a > 1 then Just else always Nothing ])
        fs = { f = \x -> Just (x + n), g = \x -> ( x, s ), h = \x -> { q = x, s = s }, k = \_ -> One s }
        gs = { fs | f = flat n s, k = \x -> if x > 1 then fs.k x else Flt 1.5 True }
        _ = log "record" (List.map (\r -> ( ( useM r.f u, useT r.g u ), ( useR r.h u, useRes r.k u ), ( r.f u, r.g u, r.k u ) )) [ fs, gs, { gs | g = chain 1 2 3 } ])
        _ = log "chain" ( useT (chain 1 2 3) 4, chain 1 2 3 4, List.map (\f -> f 9) (List.map (chain 5 6) [ 1, 2 ]) )
        _ = log "dict" (List.map (\k -> Maybe.map (\f -> both f u) (Dict.get k table)) [ "a", "b", "c", "d" ])
        _ = log "array" (List.map (\i -> Array.get i (Array.fromList ms) |> Maybe.andThen (\f -> f u)) [ 0, 1, 5, 9 ])
        _ = log "json" (List.map (\f -> D.decodeString (dec f (\x -> ( x, s ))) "{\"x\": 12}" |> Result.mapError (always "err")) ms)
        _ = log "folds"
                (List.foldl
                    (\f acc ->
                        case f acc of
                            Just x -> x + 1
                            Nothing -> acc * 2
                    )
                    u
                    ms
                )
    in
    ()


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> let _ = List.map (\( a, b, c ) -> go a b c) [ ( 3, "7", 5 ), ( 1, "xy", 2 ) ] in ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
