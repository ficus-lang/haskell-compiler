module Main exposing (main)
import Html exposing (text)

f : Int -> Int
f n =
    let
        ( inc, _ ) = ( \{ m } -> m + 1, n )
        g r = inc r
    in
    g { m = n, z = "" }
main = let _ = Debug.log "l3" (f 3) in text "done"
