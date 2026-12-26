module Main exposing (main)
import Html exposing (text)

f : Int -> ( Int, Float )
f n =
    let
        ( p, _ ) = ( 7, n )
        g () = p
    in
    ( g () + n, g () + 0.5 )
main = let _ = Debug.log "b5" (f 3) in text "done"
