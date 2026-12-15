module Main exposing (main)
import Html exposing (text)

f : Int -> Float
f n =
    let
        ( p, _ ) = ( \x -> x / 2, n )
        ( dbl, _ ) = ( \x -> x * 2, n )
        go k x = if k <= 0 then x else go (k - 1) (dbl x)
    in
    go n (p 5)
main = let _ = Debug.log "c5" (f 3) in text "done"
