module Main exposing (main)
import Html exposing (text)

type alias Ops a = { add : a -> a -> a, zero : a }
ops : Ops number
ops = { add = (+), zero = 0 }
f : Int -> ( Float, Int )
f n =
    let
        { add, zero } = ops
        sum xs = List.foldl add zero xs
    in
    ( sum [ 1.5, 2 ], sum [ n, 2 ] )
main = let _ = Debug.log "i2" (f 3) in text "done"
