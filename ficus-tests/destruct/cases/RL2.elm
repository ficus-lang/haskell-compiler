module Main exposing (main)
import Html exposing (text)

f : Int -> Float
f n =
    let
        ( r, _ ) = ( { lo = 0, hi = 10 }, n )
        width q = q.hi - q.lo
        g x = x * width r
    in
    g 0.5
main = let _ = Debug.log "l2" (f 3) in text "done"
