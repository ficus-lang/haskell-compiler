module Main exposing (main)
import Html exposing (text)

f : Int -> ( String, List Int )
f n =
    let
        ( j, _ ) = ( \a b -> a ++ b, n )
        g x = j x x
    in
    ( g "a", g [ n ] )
main = let _ = Debug.log "c3" (f 3) in text "done"
