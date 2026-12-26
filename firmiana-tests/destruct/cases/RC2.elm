module Main exposing (main)
import Html exposing (text)

f : Int -> ( String, Int )
f n =
    let
        ( mx, _ ) = ( \a b -> if a < b then b else a, n )
        g x y = mx x y
    in
    ( g "a" "b", g n 9 )
main = let _ = Debug.log "c2" (f 3) in text "done"
