module Caps exposing (main)

-- REV-1, attack 4: captured values handed over: a closure used twice, stored, captured again, captured by itself, a value with a second
-- REFERENCE: NO_KNOWN (Elm's own loops share the variables of their closures between the steps, so its output is not the program's meaning)
-- owner outside, a branch that does not use the capture, two closures over the same variables, loops whose closures change places.

import Dict exposing (Dict)


log : String -> a -> a
log =
    Debug.log


loop : Int -> (Int -> List Int) -> List Int
loop i f =
    if i <= 0 then f 0
    else
        let
            w = i :: f i
        in
        loop (i - 1) (\_ -> w)


twice : Int -> (Int -> Dict Int Int) -> Dict Int Int
twice i f =
    if i <= 0 then f 0
    else
        let
            a = Dict.insert i i (f i)
            b = Dict.insert (i + 10) 0 (f 1)
        in
        twice (i - 1) (\k -> if k > 3 then Dict.union a b else a)


branch : Int -> (Int -> List String) -> List String
branch i f =
    if i <= 0 then f 0
    else
        let
            w = String.fromInt i :: f i
            v = "v" :: f (i + 1)
        in
        branch (i - 1) (\k -> if modBy 3 k == 0 then [ "skip" ] else if k > 4 then v else w)


swap2 : Int -> (Int -> List Int) -> (Int -> List Int) -> ( List Int, List Int )
swap2 i f g =
    if i <= 0 then ( f 0, g 0 )
    else
        let
            a = i :: f i
            b = -i :: g i
        in
        swap2 (i - 1) (\_ -> b) (\k -> if k > 100 then b else a)


stored : Int -> List (Int -> List Int) -> List (List Int)
stored i fs =
    if i <= 0 then List.map (\f -> f 1) fs
    else
        let
            w = List.concatMap (\f -> f i) fs
        in
        stored (i - 1) [ \_ -> w, \k -> k :: List.take 2 w ]


outside : Int -> List Int -> (Int -> List Int) -> ( List Int, List Int )
outside i seen f =
    if i <= 0 then ( seen, f 0 )
    else
        let
            w = List.map ((+) 1) (f i)
        in
        outside (i - 1) (if i == 2 then w else seen) (\k -> if k == 0 then w else k :: w)


wrap : Int -> (Int -> Int -> List Int) -> (Int -> List Int)
wrap i f =
    if i <= 0 then f 1
    else
        let
            w = i :: f i i
        in
        wrap (i - 1) (\a b -> if a == b then w else a :: w)


self : List Int -> Int -> List Int
self xs n =
    let
        rec k = if k <= 0 then xs else k :: rec (k - 1)
        again k = if k <= 0 then rec 1 else again (k - 1) ++ rec 0
    in
    rec n ++ again 2 ++ xs


apply : (a -> b) -> a -> b
apply f x =
    f x


compose : Int -> (List Int -> List Int) -> List Int -> List Int
compose i k xs =
    if i <= 0 then k xs
    else compose (i - 1) (\ys -> k (i :: ys ++ List.take 1 xs)) xs


same : Int -> (Int -> List Int) -> (Int -> List Int) -> List Int
same i f g =
    if i <= 0 then f 0 ++ g 0
    else
        let
            w = i :: f i
        in
        if modBy 2 i == 0 then same (i - 1) (\_ -> w) (\_ -> w)
        else same (i - 1) (\_ -> w) (\_ -> g i)


two : Int -> List Int -> List Int -> (Int -> List Int) -> List Int
two i p q f =
    if i <= 0 then f 1 ++ f 2
    else if modBy 2 i == 0 then two (i - 1) (i :: q) p (\k -> if k == 1 then p else q)
    else two (i - 1) q (f i) (\k -> if k == 1 then q else p)


rec1 : Int -> (() -> { a : List Int, b : String }) -> { a : List Int, b : String }
rec1 i f =
    if i <= 0 then f ()
    else
        let
            r = f ()
            q = { r | a = i :: r.a }
            z = f ()
        in
        rec1 (i - 1) (\_ -> { q | b = q.b ++ z.b ++ "." })


go : Int -> ()
go n =
    let
        base = List.range 1 n
        _ = log "loop" ( loop n (\_ -> base), base )
        _ = log "twice" (Dict.toList (twice n (\_ -> Dict.fromList [ ( 100, n ) ])))
        _ = log "branch" (branch n (\_ -> [ "z" ]))
        _ = log "swap2" (swap2 n (\_ -> base) (\_ -> base))
        _ = log "stored" (stored n [ \_ -> base, \k -> [ k ] ])
        _ = log "outside" (outside n [] (\_ -> base))
        _ = log "wrap" (wrap n (\a b -> a :: b :: base) 7)
        _ = log "self" (self base n)
        _ = log "compose" (compose n (List.map ((*) 2)) base)
        _ = log "same" (same n (\_ -> base) (\_ -> [ 0 ]))
        _ = log "two" (two n base [ 9 ] (\_ -> base))
        _ = log "rec1" (rec1 n (\_ -> { a = base, b = "s" }))
        _ = log "apply" ( apply (\_ -> base) n, apply (\k -> if k > 2 then base else []) n, List.map (apply (\k -> k :: base)) [ 1, 2 ] )
        _ = log "base" base
    in
    ()


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> let _ = List.map go [ 0, 1, 3, 6 ] in ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
