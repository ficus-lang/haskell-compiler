module Main exposing (main)
import Html exposing (text)

type Box a = Box a Int
both : Int -> ( Int, Float )
both n =
    let
        { w } = { w = Box 3 1 }
        (Box v _) = w
    in
    ( v + n, v + 0.5 )
main = let _ = Debug.log "a1" (both 2) in text "done"
