module Main exposing (main)
import Html exposing (text)

type Box a = Box a Int
f : Int -> ( Int, Float )
f n =
    let
        { w } = { w = Box 3 1 }
        g () = case w of Box v _ -> v
        ( a, _ ) = ( g (), 1 )
    in
    ( a + n, a + 0.5 )
main = let _ = Debug.log "b6" (f 3) in text "done"
