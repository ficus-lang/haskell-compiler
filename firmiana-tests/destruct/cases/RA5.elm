module Main exposing (main)
import Html exposing (text)

type Box a = Box a Int
f : Int -> Float
f n =
    let
        { w } = { w = Box (Box 3 1) n }
        (Box u _) = w
        (Box v _) = u
    in
    v + 0.5
main = let _ = Debug.log "a5" (f 2) in text "done"
