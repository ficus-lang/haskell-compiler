module Main exposing (main)
import Html exposing (text)

f : Int -> ( Float, String )
f n =
    let
        ( p, _ ) = ( 7, n )
        g x = ( p, x )
    in
    g "s"
main = let _ = Debug.log "a4" (f 3) in text "done"
