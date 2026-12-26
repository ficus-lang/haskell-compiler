module Main exposing (main)
import Html exposing (text)

f : Int -> ( String, Int )
f n =
    let
        ( fst, snd ) = ( \( a, _ ) -> a, \( _, b ) -> b )
        swap p = ( snd p, fst p )
    in
    ( swap ( n, "a" ) |> fst, swap ( n, "a" ) |> snd )
main = let _ = Debug.log "i4" (f 3) in text "done"
