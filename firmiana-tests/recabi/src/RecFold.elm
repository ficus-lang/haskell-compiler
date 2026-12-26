module RecFold exposing (main)

{-| PERF-recabi: record and tuple accumulators of known-function loops outside module Iter (Firmiana.Mono.RecAbi).
-}

import Array exposing (Array)
import Dict exposing (Dict)
import Set exposing (Set)


size : Int
size =
    1000


show : String -> a -> ()
show name value =
    let
        _ =
            Debug.log name value
    in
    ()


type alias Acc =
    { sum : Int, count : Int }


type alias Acc3 =
    { sum : Int, count : Int, mx : Int }


type alias Named =
    { name : String, total : Int, seen : List Int }


type alias Nested =
    { inner : Acc, last : Float }


step : Int -> Acc -> Acc
step x r =
    { sum = r.sum + x, count = r.count + 1 }


step3 : Int -> Acc3 -> Acc3
step3 x r =
    { sum = r.sum + x, count = r.count + 1, mx = max r.mx x }


stepNamed : Int -> Named -> Named
stepNamed x r =
    if modBy 97 x == 3 then
        { r | name = r.name ++ String.fromInt x ++ ",", total = r.total + x, seen = x :: r.seen }

    else
        { r | total = r.total + x }


stepNested : Int -> Nested -> Nested
stepNested x r =
    { inner = step x r.inner, last = toFloat x / 4 }


stepPair : Int -> ( Int, Int ) -> ( Int, Int )
stepPair x ( lo, hi ) =
    ( min lo x, max hi x )


-- a user's polymorphic loop, called with known functions
myFold : (a -> b -> b) -> b -> List a -> b
myFold f acc xs =
    case xs of
        [] ->
            acc

        x :: rest ->
            myFold f (f x acc) rest


-- the accumulator also kept in a list (a constructor argument)
history : (a -> b -> b) -> b -> List b -> List a -> List b
history f acc seen xs =
    case xs of
        [] ->
            acc :: seen

        x :: rest ->
            history f (f x acc) (acc :: seen) rest


-- an early exit that returns the accumulator, or Nothing
untilOver : Int -> (a -> Acc -> Acc) -> Acc -> List a -> Maybe Acc
untilOver limit f acc xs =
    if acc.sum > limit then
        Just acc

    else
        case xs of
            [] ->
                Nothing

            x :: rest ->
                untilOver limit f (f x acc) rest


zero : Acc
zero =
    { sum = 0, count = 0 }


results : List Int -> Array Int -> List ()
results l a =
    let
        d =
            Dict.fromList (List.map (\i -> ( i, i * 3 )) l)

        s =
            Set.fromList (List.map (\i -> modBy 37 i) l)
    in
    [ show "list foldl step" (List.foldl step zero l)
    , show "list foldr step" (List.foldr step zero l)
    , show "list foldl lambda" (List.foldl (\x r -> { sum = r.sum - x, count = r.count + 2 }) zero l)
    , show "list foldl step3" (List.foldl step3 { sum = 0, count = 0, mx = -1 } l)
    , show "list foldl named" (List.foldl stepNamed { name = "", total = 0, seen = [] } l)
    , show "list foldl nested" (List.foldl stepNested { inner = zero, last = 0 } l)
    , show "list foldl pair" (List.foldl stepPair ( 1000000, -1 ) l)
    , show "list foldl triple" (List.foldl (\x ( p, q, r ) -> ( p + x, q * 3 + x |> modBy 1009, r ++ (if x == 5 then "five" else "") )) ( 0, 1, "" ) l)
    , show "array foldl step" (Array.foldl step zero a)
    , show "array foldr step3" (Array.foldr step3 { sum = 0, count = 0, mx = 0 } a)
    , show "dict foldl" (Dict.foldl (\k v r -> { sum = r.sum + k * v |> modBy 1000003, count = r.count + 1 }) zero d)
    , show "dict foldr named" (Dict.foldr (\k _ r -> stepNamed k r) { name = "d:", total = 0, seen = [] } d)
    , show "set foldl" (Set.foldl step zero s)
    , show "string foldl" (String.foldl (\c r -> { r | sum = r.sum + Char.toCode c, count = r.count + 1 }) zero "record accumulators")
    , show "myFold step" (myFold step zero l)
    , show "myFold pair" (myFold stepPair ( 0, 0 ) l)
    , show "history" (history step zero [] (List.take 5 l))
    , show "untilOver hit" (untilOver 5000 step zero l)
    , show "untilOver miss" (untilOver 50000000 step zero l)
    , show "twice" (let r = List.foldl step zero l in ( r, List.foldl step r l ))
    , show "count only" (List.foldl step zero l).count
    ]


main : Program () () ()
main =
    let
        l =
            List.map (\i -> i * 7 + 1) (List.range 0 (size - 1))
    in
    Platform.worker
        { init = \_ -> ( List.foldl (\_ m -> m) () (results l (Array.fromList l)), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
