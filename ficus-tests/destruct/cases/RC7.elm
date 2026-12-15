module Main exposing (main)
import Html exposing (text)

type Box a = Box a Int
f : Int -> ( Int, Float )
f n =
    let
        ( w, _ ) = ( Box 3 1, n )
        v = case w of Box x _ -> x
    in
    ( v + n, v + 0.5 )
main = let _ = Debug.log "c7" (f 3) in text "done"
