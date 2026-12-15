module Main exposing (main)
import Html exposing (text)

type alias Ops a = { add : a -> a -> a, zero : a }
ops : Ops number
ops = { add = (+), zero = 0 }
type Box a = Box a Int
f1 : Int -> ( Float, Int )
f1 n =
    let
        t = ops
        add = case t of r -> r.add
        zero = case t of r -> r.zero
        sum xs = List.foldl add zero xs
    in
    ( sum [ 1.5, 2 ], sum [ n, 2 ] )
f2 : Int -> ( String, Int )
f2 n =
    let
        t = ( \( a, _ ) -> a, \( _, b ) -> b )
        fst = case t of ( x, _ ) -> x
        snd = case t of ( _, x ) -> x
        swap p = ( snd p, fst p )
    in
    ( swap ( n, "a" ) |> fst, swap ( n, "a" ) |> snd )
f3 : Int -> List ( Int, Float )
f3 n =
    let
        t = ( .x, \v r -> { r | x = v } )
        get = case t of ( x, _ ) -> x
        set = case t of ( _, x ) -> x
        bump r = set (get r + 1) r
        r1 = bump { x = n, y = "q" }
        r2 = bump { x = 1.5, w = 'c' }
    in
    [ ( r1.x, r2.x ) ]
f4 : Int -> ( ( Int, Float ), Float )
f4 n =
    let
        t = { w = Box 3 1 }
        w = case t of r -> r.w
        v = case w of Box x _ -> x
        t2 = { w = Box (Box 3 1) n }
        w2 = case t2 of r -> r.w
        u2 = case w2 of Box x _ -> x
        v2 = case u2 of Box x _ -> x
    in
    ( ( v + n, v + 0.5 ), v2 + 0.5 )
main = let _ = Debug.log "j1" ( f1 3, f2 3, ( f3 3, f4 2 ) ) in text "done"
