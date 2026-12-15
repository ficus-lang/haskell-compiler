module Main exposing (main)
import Html exposing (text)

f : Int -> ( Float, Float, Float )
f n =
    let
        ( lo, hi ) = ( 1, 10 )
        box = { l = lo, h = hi }
        pt = ( lo, hi )
        ls = [ lo, hi ]
    in
    ( box.l / 4, Tuple.second pt / 4, List.sum ls / 4 )
main = let _ = Debug.log "e5" (f 3) in text "done"
